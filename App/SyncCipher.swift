import CashCore
import CryptoKit
import Foundation
import Security

struct SyncCipher: Sendable {
    let epoch: String
    let key: BackupKey
    private let encryption: SymmetricKey

    init(epoch: String, key: BackupKey) {
        self.epoch = epoch
        self.key = key
        encryption = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key.bytes),
                                            salt: Data(), info: Data("CashManagement.sync.v1.body".utf8),
                                            outputByteCount: 32)
    }

    private func seal(_ bytes: Data, label: String) throws -> String {
        let aad = Data((epoch + "\n" + label).utf8)
        let box = try AES.GCM.seal(bytes, using: encryption, authenticating: aad)
        guard let data = box.combined else { throw SyncError.invalidRecord }
        return data.base64EncodedString()
    }

    private func open(_ text: String, label: String) throws -> Data {
        guard let bytes = Data(base64Encoded: text) else { throw SyncError.invalidRecord }
        let aad = Data((epoch + "\n" + label).utf8)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: encryption, authenticating: aad)
    }

    private static let marker = Data("CashManagement.sync.v1".utf8)
    func check() throws -> String { try seal(Self.marker, label: "check") }

    func verify(_ check: String) throws {
        guard (try? open(check, label: "check")) == Self.marker else { throw SheetSyncError.password }
    }

    func seal(_ change: SyncChange, uploadID: String, sequence: Int) throws -> String {
        let raw = try change.encoded()
        let compressed = try (raw as NSData).compressed(using: .lzfse) as Data
        return try seal(compressed.count < raw.count ? compressed : raw, label: uploadID + "\n" + String(sequence))
    }

    func open(uploadID: String, sequence: Int, body: String) throws -> SyncChange {
        do {
            let bytes = try open(body, label: uploadID + "\n" + String(sequence))
            let data = bytes.first == 0x7b ? bytes : try (bytes as NSData).decompressed(using: .lzfse) as Data
            return try SyncChange(decoding: data)
        } catch { throw SyncError.invalidRecord }
    }
}

@MainActor
final class SyncKeys {
    private let connected = "CashManagement.DeviceSync.connected"
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "CashManagement.DeviceSync",
        kSecAttrAccount as String: "epochs"
    ]
    #if DEBUG
    var failCleanup = false
    private var memory = [String: BackupKey]()
    #endif

    private func read() throws -> [String: BackupKey] {
        #if DEBUG
        if BackupEnvironment.demo { return memory }
        #endif
        guard UserDefaults.standard.bool(forKey: connected) else { return [:] }
        var search = query
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess,
              let bytes = result as? Data,
              let keys = try? JSONDecoder().decode([String: BackupKey].self, from: bytes),
              keys.values.allSatisfy({ $0.salt.count == 16 && $0.bytes.count == 32 })
        else { throw SheetSyncError.keychain }
        return keys
    }

    func cipher(for epoch: String) throws -> SyncCipher {
        guard let key = try read()[epoch] else { throw SheetSyncError.keychain }
        return SyncCipher(epoch: epoch, key: key)
    }

    // The previous key must still work if starting or joining a replacement fails before the store commits.
    func save(_ cipher: SyncCipher, keeping previous: String? = nil) throws {
        var keys = [cipher.epoch: cipher.key]
        if let previous, previous != cipher.epoch { keys[previous] = try read()[previous] }
        #if DEBUG
        if BackupEnvironment.demo {
            if failCleanup && previous == nil && memory[cipher.epoch] != nil {
                failCleanup = false
                throw SheetSyncError.keychain
            }
            memory = keys
            return
        }
        #endif
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(keys),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SheetSyncError.keychain }
        UserDefaults.standard.set(true, forKey: connected)
    }

    func remove() throws {
        #if DEBUG
        if BackupEnvironment.demo { memory.removeAll(); return }
        #endif
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SheetSyncError.keychain }
        UserDefaults.standard.removeObject(forKey: connected)
    }
}
