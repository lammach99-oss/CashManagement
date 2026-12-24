import CashCore
import Foundation
import Observation
import SwiftData

struct BackupCopy: Identifiable, Hashable, Decodable {
    let id: String
    let date: Date
    let bytes: Int
    let appVersion: String
}

enum BackupError: LocalizedError {
    case password, weakPassword, damaged, newerVersion, notConnected, network, sheetFull, storage

    var errorDescription: String? {
        switch self {
        case .password: return "Mật khẩu không đúng hoặc bản sao lưu đã bị thay đổi."
        case .weakPassword: return "Hãy dùng mật khẩu có ít nhất 8 ký tự."
        case .damaged: return "Bản sao lưu bị hỏng hoặc không hợp lệ."
        case .newerVersion: return "Hãy cập nhật ứng dụng trước khi khôi phục bản sao lưu này."
        case .notConnected: return "Hãy kết nối Google Sheet trước khi sao lưu hoặc khôi phục."
        case .network: return "Không kết nối được Google Sheet. Hãy thử lại."
        case .sheetFull: return "Không đủ chỗ trên Google Sheet để lưu bản sao."
        case .storage: return "Không đọc hoặc ghi được dữ liệu. Hãy mở khóa iPhone và kiểm tra dung lượng."
        }
    }
}

@MainActor @Observable final class BackupStore {
    static let shared = BackupStore()

    private(set) var isOn = false
    private(set) var lastBackup: Date?
    private(set) var isWorking = false
    private(set) var lastError: String?
    private(set) var restorePending = false
    var captureBlocked: Bool { restorePending || RestoreFiles.pending }
    var previousDataDate: Date? { RestoreFiles.previousDate }

    private static let revisionKey = "backup.revision"
    private static let uploadedKey = "backup.uploaded"
    private static let dateKey = "backup.date"

    private init() {
        guard !BackupEnvironment.demo else { return }
        lastBackup = UserDefaults.standard.object(forKey: Self.dateKey) as? Date
        do { isOn = try BackupKey.read() != nil }
        catch { lastError = BackupError.storage.localizedDescription }
    }

    static func changed() {
        guard !BackupEnvironment.demo else { return }
        UserDefaults.standard.set(UUID().uuidString, forKey: revisionKey)
    }

    private func begin() throws {
        guard !BackupEnvironment.demo, !restorePending else { throw BackupError.storage }
        guard !isWorking else { throw SheetSyncError.busy }
        isWorking = true
        lastError = nil
    }

    private func failure(_ error: Error) -> Error {
        let safe: Error
        switch error {
        case let backup as BackupError: safe = backup
        case SheetSyncError.network: safe = BackupError.network
        case let sheet as SheetSyncError: safe = sheet
        default: safe = BackupError.storage
        }
        lastError = safe.localizedDescription
        return safe
    }

    private func perform<T>(_ work: () async throws -> T) async throws -> T {
        try begin()
        defer { isWorking = false }
        do { return try await work() } catch { throw failure(error) }
    }

    func setPassword(_ password: String) async throws {
        try await perform {
            guard password.count >= 8 else { throw BackupError.weakPassword }
            let key = try await Task.detached { try BackupKey.derive(password) }.value
            try BackupKey.store(key)
            isOn = true
        }
    }

    func turnOff() throws {
        try begin()
        defer { isWorking = false }
        do {
            try BackupKey.store(nil)
            isOn = false
        } catch { throw failure(error) }
    }

    private func connection() throws -> SheetConnection {
        guard let target = SheetSync.shared.backupConnection else { throw BackupError.notConnected }
        return target
    }

    func backUpIfNeeded() async {
        guard !BackupEnvironment.demo, !restorePending, !isWorking,
              SheetSync.shared.backupConnection != nil else { return }
        if !isOn { isOn = (try? BackupKey.read()) != nil }
        guard isOn else { return }
        let defaults = UserDefaults.standard
        var changed = defaults.string(forKey: Self.revisionKey) != defaults.string(forKey: Self.uploadedKey)
        // A populated store upgraded from an earlier release has no revision yet.
        if !changed, lastBackup == nil, let context = try? NoticeStore.container().mainContext {
            changed = ((try? context.fetchCount(FetchDescriptor<StoredNotice>())) ?? 0) > 0 ||
                ((try? context.fetchCount(FetchDescriptor<StoredAsset>())) ?? 0) > 0
        }
        guard BackupSchedule.due(last: lastBackup, changed: changed, now: Date(), calendar: .current) else { return }
        try? await backUpNow()
    }

    private func archive() async throws -> (file: Data, revision: String?) {
        guard let key = try BackupKey.read() else { throw BackupError.password }
        let context = try NoticeStore.container().mainContext
        // Pre-1.3 notices may still be waiting for their first sync.
        let missing = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.syncID == nil })
        for record in try context.fetch(missing) { record.syncID = UUID().uuidString }
        if context.hasChanges {
            do { try NoticeStore.save(context) }
            catch { context.rollback(); throw error }
        }
        let revision = UserDefaults.standard.string(forKey: Self.revisionKey)
        let url = RestoreFiles.store
        let data = try await Task.detached { try BackupArchive.seal(store: url, key: key) }.value
        return (data, revision)
    }

    func backUpNow() async throws {
        try await perform {
            let target = try connection()
            let (data, revision) = try await archive()
            guard let parts = BackupHeader.parts(data) else { throw BackupError.storage }
            let id = UUID().uuidString
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4"
            for (index, chunk) in parts.enumerated() {
                let request = SheetSync.BackupRequest(action: "save", id: id, index: index, bytes: data.count,
                                                     appVersion: version, chunk: chunk)
                _ = try await SheetSync.shared.backup(request, on: target)
            }
            // Changes committed during upload belong to the next backup.
            let date = Date()
            UserDefaults.standard.set(revision, forKey: Self.uploadedKey)
            UserDefaults.standard.set(date, forKey: Self.dateKey)
            lastBackup = date
        }
    }

    func copies() async throws -> [BackupCopy] {
        try await perform {
            let reply = try await SheetSync.shared.backup(.init(action: "list"), on: connection())
            guard let copies = reply.copies, copies.count <= 7,
                  copies.allSatisfy({ BackupHeader.partCount(bytes: $0.bytes) != nil }) else {
                throw BackupError.damaged
            }
            return copies.sorted { $0.date > $1.date }
        }
    }

    func exportFile() async throws -> URL {
        try await perform {
            let data = try await archive().file
            let folder = try BackupArchive.temporaryDirectory()
            let url = folder.appendingPathComponent("SoGiaoDich.sogiaodich")
            do { try data.write(to: url, options: .completeFileProtection) }
            catch { try? FileManager.default.removeItem(at: folder); throw error }
            Task {
                try? await Task.sleep(for: .seconds(3600))
                try? FileManager.default.removeItem(at: folder)
            }
            return url
        }
    }

    func stageRestore(copy: BackupCopy, password: String) async throws {
        try await perform {
            let target = try connection()
            guard let count = BackupHeader.partCount(bytes: copy.bytes) else { throw BackupError.damaged }
            var data = Data()
            for index in 0..<count {
                let request = SheetSync.BackupRequest(action: "read", id: copy.id, index: index)
                let reply = try await SheetSync.shared.backup(request, on: target)
                guard let chunk = reply.chunk, chunk.utf8.count <= BackupHeader.partSize,
                      let part = Data(base64Encoded: chunk),
                      part.count == min(BackupHeader.partSize / 4 * 3, copy.bytes - data.count)
                else { throw BackupError.damaged }
                data.append(part)
            }
            guard data.count == copy.bytes else { throw BackupError.damaged }
            try await restore(data, password: password)
        }
    }

    func stageRestore(file: URL, password: String) async throws {
        try await perform {
            let data = try await Task.detached {
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                return try BackupArchive.read(file, limit: BackupHeader.maxBytes)
            }.value
            try await restore(data, password: password)
        }
    }

    private func restore(_ data: Data, password: String) async throws {
        let raw = try await Task.detached { try BackupArchive.open(data, password: password) }.value
        try RestoreFiles.stage(raw, replacing: NoticeStore.container().mainContext)
        restorePending = true
    }

    func stagePreviousData() throws {
        try begin()
        defer { isWorking = false }
        do {
            try RestoreFiles.stage(nil, replacing: NoticeStore.container().mainContext)
            restorePending = true
        } catch { throw failure(error) }
    }
}
