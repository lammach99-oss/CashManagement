import CashCore
import CommonCrypto
import Compression
import CryptoKit
import Foundation
import Security
import SQLite3

struct BackupKey: Codable, Sendable {
    let salt: Data
    let bytes: Data

    static func derive(_ password: String, salt: Data? = nil) throws -> Self {
        var random = [UInt8](repeating: 0, count: 16)
        if salt == nil, SecRandomCopyBytes(kSecRandomDefault, 16, &random) != errSecSuccess {
            throw BackupError.storage
        }
        let salt = salt ?? Data(random)
        guard salt.count == 16 else { throw BackupError.damaged }
        var key = [UInt8](repeating: 0, count: 32)
        // Keyboards may compose Vietnamese letters differently.
        let password = password.precomposedStringWithCanonicalMapping
        let result = password.withCString { text in
            salt.withUnsafeBytes { buffer in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), text, password.utf8.count,
                                      buffer.bindMemory(to: UInt8.self).baseAddress!, salt.count,
                                      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                      BackupHeader.rounds, &key, 32)
            }
        }
        guard result == kCCSuccess else { throw BackupError.storage }
        return Self(salt: salt, bytes: Data(key))
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "CashManagement.Backup",
         kSecAttrAccount as String: "backup"]
    }

    static func read() throws -> Self? {
        guard !BackupEnvironment.demo, UserDefaults.standard.bool(forKey: "backup.enabled") else { return nil }
        var search = query
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = try? JSONDecoder().decode(Self.self, from: data),
              key.salt.count == 16, key.bytes.count == 32 else { throw BackupError.storage }
        return key
    }

    static func store(_ key: Self?) throws {
        guard !BackupEnvironment.demo else { throw BackupError.storage }
        if let key {
            let values: [String: Any] = [
                kSecValueData as String: try JSONEncoder().encode(key),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw BackupError.storage }
        } else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw BackupError.storage }
        }
        UserDefaults.standard.set(key != nil, forKey: "backup.enabled")
    }
}

enum BackupEnvironment {
    static var demo: Bool {
        #if DEBUG
        return DemoScreen.current != nil
        #else
        return false
        #endif
    }
}

enum BackupArchive {
    static var build: UInt32 {
        UInt32(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    static func temporaryDirectory() throws -> URL {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("SGD-" + UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false,
                                  attributes: [.protectionKey: FileProtectionType.complete])
        return folder
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size > 0, size <= UInt64(limit) else { throw BackupError.damaged }
        try file.seek(toOffset: 0)
        guard let data = try file.read(upToCount: Int(size) + 1), data.count == Int(size) else {
            throw BackupError.damaged
        }
        return data
    }

    static func seal(store: URL, key: BackupKey) throws -> Data {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("snapshot")
        try snapshot(from: store, to: url)
        try stripSyncCopy(url)
        try check(url)
        let raw = try read(url, limit: BackupHeader.maxOriginal)
        guard let header = BackupHeader(build: build, salt: key.salt, originalBytes: raw.count) else {
            throw BackupError.storage
        }
        let compressed = try (raw as NSData).compressed(using: .lzfse) as Data
        guard compressed.count <= BackupHeader.maxBytes - BackupHeader.length - 28 else {
            throw BackupError.storage
        }
        let box = try AES.GCM.seal(compressed, using: SymmetricKey(data: key.bytes), authenticating: header.data)
        guard let combined = box.combined else { throw BackupError.storage }
        return header.data + combined
    }

    static func open(_ data: Data, password: String) throws -> Data {
        guard BackupHeader.partCount(bytes: data.count) != nil,
              let header = BackupHeader(data: data.prefix(BackupHeader.length)) else { throw BackupError.damaged }
        let key = try BackupKey.derive(password, salt: header.salt)
        let compressed: Data
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(BackupHeader.length))
            compressed = try AES.GCM.open(box, using: SymmetricKey(data: key.bytes), authenticating: header.data)
        } catch { throw BackupError.password }
        guard header.build <= build else { throw BackupError.newerVersion }
        // One spare byte distinguishes exact output from a full, truncated buffer.
        let capacity = header.originalBytes + 1
        var raw = Data(count: capacity)
        let count = raw.withUnsafeMutableBytes { output in
            compressed.withUnsafeBytes { input in
                compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          input.bindMemory(to: UInt8.self).baseAddress!, compressed.count,
                                          nil, COMPRESSION_LZFSE)
            }
        }
        guard count == header.originalBytes else { throw BackupError.damaged }
        raw.removeLast()
        return raw
    }

    private static func database(_ url: URL, flags: Int32) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let db = handle else {
            sqlite3_close(handle)
            throw BackupError.storage
        }
        return db
    }

    static func snapshot(from source: URL, to target: URL) throws {
        try Data().write(to: target, options: .completeFileProtection)
        let input = try database(source, flags: SQLITE_OPEN_READONLY)
        defer { sqlite3_close(input) }
        let output = try database(target, flags: SQLITE_OPEN_READWRITE)
        defer { sqlite3_close(output) }
        guard let copy = sqlite3_backup_init(output, "main", input, "main") else { throw BackupError.storage }
        let step = sqlite3_backup_step(copy, -1)
        let finish = sqlite3_backup_finish(copy)
        guard step == SQLITE_DONE, finish == SQLITE_OK,
              sqlite3_exec(output, "PRAGMA journal_mode=DELETE", nil, nil, nil) == SQLITE_OK else {
            throw BackupError.storage
        }
    }

    // Only touch the isolated SQLite snapshot. Vacuum removes the freed base pages before encryption.
    static func stripSyncCopy(_ url: URL) throws {
        let db = try database(url, flags: SQLITE_OPEN_READWRITE)
        defer { sqlite3_close(db) }
        func exists(_ table: String) throws -> Bool {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            let query = "SELECT 1 FROM sqlite_master WHERE name = '\(table)' COLLATE NOCASE"
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { throw BackupError.storage }
            switch sqlite3_step(statement) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw BackupError.storage
            }
        }
        var changed = false
        for table in ["ZSTOREDSYNCBASE", "ZSTOREDSYNCSTATE"] {
            guard try exists(table) else { continue }
            guard sqlite3_exec(db, "DELETE FROM \(table)", nil, nil, nil) == SQLITE_OK else { throw BackupError.storage }
            if sqlite3_changes(db) > 0 { changed = true }
        }
        if changed, sqlite3_exec(db, "VACUUM", nil, nil, nil) != SQLITE_OK { throw BackupError.storage }
    }

    static func check(_ url: URL) throws {
        let db = try database(url, flags: SQLITE_OPEN_READONLY)
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT Z_VERSION FROM Z_METADATA LIMIT 1", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { throw BackupError.damaged }
        sqlite3_finalize(statement)
        statement = nil
        guard sqlite3_prepare_v2(db, "PRAGMA integrity_check", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0),
              String(cString: value) == "ok", sqlite3_step(statement) == SQLITE_DONE else {
            throw BackupError.damaged
        }
    }
}
