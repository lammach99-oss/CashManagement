import CashCore
import Foundation
import Observation
import SwiftData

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
        case .storage: return "Không đọc hoặc ghi được dữ liệu. Hãy mở khóa máy và kiểm tra dung lượng."
        }
    }
}

@MainActor @Observable final class BackupStore {
    static let shared = BackupStore()

    private(set) var isOn = false
    private(set) var lastBackup: Date?
    private(set) var isWorking = false
    private(set) var uploadError: String?
    private var storageError: String?
    var lastError: String? { storageError ?? uploadError }
    var canRetryUpload: Bool { storageError == nil && uploadError != nil }
    var needsJoin: Bool { DeviceSync.shared.historyFound && !DeviceSync.shared.isOn }
    private(set) var restoreState = RestoreState.idle
    var restorePending: Bool { restoreState == .staged }
    var writeError: NoticeError? {
        switch restoreState {
        case .idle: return nil
        case .preparing: return .restoring
        case .staged: return .restorePending
        }
    }
    var captureBlocked: Bool {
        get throws {
            do { return try restoreState.blocksWrites || RestoreFiles.pending() }
            catch { throw NoticeError.openStore }
        }
    }
    private(set) var previousDataDate: Date?

    func refreshPreviousDate() {
        do { previousDataDate = try RestoreFiles.previousDate() }
        catch { storageError = BackupError.storage.localizedDescription }
    }

    private static let revisionKey = "backup.revision"
    private static let uploadedKey = "backup.uploaded"
    private static let dateKey = "backup.date"

    private init() {
        guard !BackupEnvironment.demo else { return }
        lastBackup = UserDefaults.standard.object(forKey: Self.dateKey) as? Date
        do { isOn = try BackupKey.read() != nil }
        catch { storageError = BackupError.storage.localizedDescription }
    }

    func resetHistory() {
        UserDefaults.standard.removeObject(forKey: Self.uploadedKey)
        UserDefaults.standard.removeObject(forKey: Self.dateKey)
        lastBackup = nil
        clearErrors(includingUpload: true)
    }

    static func changed() {
        guard !BackupEnvironment.demo else { return }
        UserDefaults.standard.set(UUID().uuidString, forKey: revisionKey)
    }

    private func begin(upload: Bool = false) throws {
        guard !BackupEnvironment.demo, !restorePending else { throw BackupError.storage }
        guard !isWorking else { throw SheetSyncError.busy }
        isWorking = true
        clearErrors(includingUpload: upload)
    }

    private func clearErrors(includingUpload: Bool) {
        storageError = nil
        if includingUpload { uploadError = nil }
    }

    #if DEBUG
    static func checkUploadRetry() -> Bool {
        let store = BackupStore()
        store.uploadError = BackupError.network.localizedDescription
        store.clearErrors(includingUpload: false)
        guard store.canRetryUpload, store.lastError == BackupError.network.localizedDescription else { return false }
        store.clearErrors(includingUpload: true)
        return !store.canRetryUpload && store.lastError == nil
    }
    #endif

    private func failure(_ error: Error) -> Error {
        let safe: Error
        switch error {
        case let backup as BackupError: safe = backup
        case SheetSyncError.network: safe = BackupError.network
        case let sheet as SheetSyncError: safe = sheet
        default: safe = BackupError.storage
        }
        return safe
    }

    private func perform<T>(upload: Bool = false, _ work: () async throws -> T) async throws -> T {
        try begin(upload: upload)
        defer { isWorking = false }
        do { return try await work() } catch {
            let safe = failure(error)
            if upload { uploadError = safe.localizedDescription }
            throw safe
        }
    }

    func setPassword(_ password: String) async throws {
        try await perform {
            guard password.count >= 8 else { throw BackupError.weakPassword }
            let key = try await Task.detached { try BackupKey.derive(password) }.value
            try BackupKey.store(key)
            resetHistory()
            isOn = true
        }
        Task { await backUpIfNeeded() }
    }

    func turnOff() throws {
        try begin()
        defer { isWorking = false }
        do {
            try BackupKey.store(nil)
            resetHistory()
            isOn = false
        } catch { throw failure(error) }
    }

    private func connection() throws -> SheetConnection {
        guard let target = SheetSync.shared.backupConnection else { throw BackupError.notConnected }
        return target
    }

    func backUpIfNeeded() async {
        guard !BackupEnvironment.demo, !restoreState.blocksWrites, !isWorking,
              !needsJoin, !SheetSync.shared.waitingForRestore, SheetSync.shared.backupConnection != nil else { return }
        if !isOn { isOn = (try? BackupKey.read()) != nil }
        guard isOn else { return }
        let defaults = UserDefaults.standard
        guard BackupSchedule.due(last: lastBackup, revision: defaults.string(forKey: Self.revisionKey),
                                 uploaded: defaults.string(forKey: Self.uploadedKey),
                                 now: Date(), calendar: .current) else { return }
        // An untouched store has nothing worth replacing an older copy.
        guard (try? SheetSync.hasLocalData(in: NoticeStore.container().mainContext, forBackup: true)) == true else { return }
        try? await backUpNow()
    }

    private func archive() async throws -> (file: Data, revision: String?) {
        guard let key = try BackupKey.read() else { throw BackupError.password }
        let context = try NoticeStore.container().mainContext
        // Pre-1.3 notices may still be waiting for their first sync.
        let missing = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.syncID == nil })
        for record in try context.fetch(missing) { record.syncID = UUID().uuidString }
        if context.hasChanges { try AfterSave.saveOnly(context) }
        let revision = UserDefaults.standard.string(forKey: Self.revisionKey)
        let url = RestoreFiles.store
        let data = try await Task.detached { try BackupArchive.seal(store: url, key: key) }.value
        return (data, revision)
    }

    func backUpNow() async throws {
        guard !needsJoin else { throw SheetSyncError.syncOn }
        try await perform(upload: true) {
            let target = try connection()
            try await SheetSync.shared.prepareBackup(on: target)
            let (data, revision) = try await archive()
            guard let parts = BackupHeader.parts(data) else { throw BackupError.storage }
            let id = UUID().uuidString
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4"
            for (index, chunk) in parts.enumerated() {
                let request = SheetSync.BackupRequest(action: "save", id: id, index: index, bytes: data.count,
                                                     appVersion: version, chunk: chunk)
                _ = try await SheetSync.shared.backup(request, on: target)
            }
            guard let active = SheetSync.shared.backupConnection,
                  active.url == target.url, active.token == target.token, !SheetSync.shared.waitingForRestore
            else { throw BackupError.notConnected }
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
            guard let list = reply.copies else { throw BackupError.damaged }
            return list.copies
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

    enum Source {
        case copy(BackupCopy)
        case file(URL)
    }

    // Called synchronously by the confirmation button, before creating the download task.
    func startRestore(_ source: Source, password: String) throws -> Task<Void, Error> {
        let context = try NoticeStore.container().mainContext
        try RestoreFiles.requireSyncOff(in: context)
        try begin()
        restoreState = .preparing
        return Task { @MainActor in
            defer { isWorking = false }
            do {
                let data = try await download(source)
                let raw = try await Task.detached { try BackupArchive.open(data, password: password) }.value
                try Task.checkCancellation()
                try RestoreFiles.stage(raw, replacing: context)
                restoreState = .staged
            } catch {
                restoreState = .idle
                do { try RestoreFiles.replay(in: context) }
                catch { throw failure(BackupError.storage) }
                throw failure(error)
            }
        }
    }

    private func download(_ source: Source) async throws -> Data {
        switch source {
        case .copy(let copy):
            let target = try connection()
            guard let count = BackupHeader.partCount(bytes: copy.bytes) else { throw BackupError.damaged }
            var data = Data()
            for index in 0..<count {
                let request = SheetSync.BackupRequest(action: "read", id: copy.id, index: index)
                let reply = try await SheetSync.shared.backup(request, on: target)
                let length = min(BackupHeader.partSize / 4 * 3, copy.bytes - data.count)
                guard let chunk = reply.chunk, chunk.utf8.count == (length + 2) / 3 * 4,
                      let part = Data(base64Encoded: chunk), part.count == length
                else { throw BackupError.damaged }
                data.append(part)
            }
            return data
        case .file(let file):
            return try await Task.detached {
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                return try BackupArchive.read(file, limit: BackupHeader.maxBytes)
            }.value
        }
    }

    func stagePreviousData() throws {
        try RestoreFiles.requireSyncOff(in: NoticeStore.container().mainContext)
        try begin()
        defer { isWorking = false }
        do {
            try RestoreFiles.stage(nil, replacing: NoticeStore.container().mainContext)
            restoreState = .staged
        } catch { throw failure(error) }
    }
}
