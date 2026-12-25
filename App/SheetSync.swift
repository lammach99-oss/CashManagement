import CashCore
import Foundation
import Observation
import Security
import SwiftData
import UIKit

private let sheetTimeout: TimeInterval = 60

enum SheetSyncError: LocalizedError {
    case invalidCode, busy, waiting, keychain, localData, network, access, response, outdated, refused(String?)

    var errorDescription: String? {
        switch self {
        case .invalidCode: return "Mã kết nối không hợp lệ. Hãy sao chép lại cả ô."
        case .waiting: return "Hãy khôi phục bản sao lưu hoặc chọn bắt đầu mới trước khi đồng bộ."
        case .busy: return "Đang đồng bộ. Hãy thử lại sau."
        case .keychain: return "Không truy cập được chuỗi khóa. Hãy mở khóa iPhone rồi thử lại."
        case .localData: return "Không cập nhật được dữ liệu trên iPhone."
        case .network: return "Không kết nối được Google Sheet. Hãy thử lại."
        case .access: return "Hãy đặt quyền truy cập ứng dụng web thành “Bất kỳ ai”."
        case .response: return "Phản hồi không hợp lệ. Hãy kiểm tra URL và quyền “Bất kỳ ai”."
        case .outdated: return "Hãy dán tập lệnh mới vào Apps Script và triển khai phiên bản mới rồi đồng bộ lại."
        case .refused(let code):
            switch code {
            case "creditLayout": return "Cột A đến G của trang Tín dụng đã bị đổi. Hãy đưa về như cũ."
            case "goldLayout": return "Cột A đến I hoặc phần tổng hợp K–L của trang Vàng đã bị đổi. Hãy đưa về như cũ."
            case "layout": return "Cột A đến I của trang Giao dịch đã bị đổi. Hãy đưa về như cũ rồi đồng bộ lại."
            case "token": return "Mã kết nối không còn đúng. Hãy tạo mã mới trong Google Sheet rồi kết nối lại."
            case "busy": return "Google Sheet đang bận. Hãy thử lại sau."
            case "data": return "Dữ liệu đồng bộ không hợp lệ."
            case "write": return "Không ghi được vào Google Sheet. Hãy thử lại sau."
            default: return "Google Sheet từ chối đồng bộ. Hãy kiểm tra mã kết nối và tập lệnh."
            }
        }
    }
}

@MainActor @Observable final class SheetSync {
    static let shared = SheetSync()
    enum Status: Equatable { case disconnected, idle, syncing, failed(String) }

    private(set) var status: Status = .disconnected
    private(set) var spreadsheetName: String?
    private(set) var lastSuccess: Date?
    private(set) var waitingID: UUID?
    var waitingForRestore: Bool { waitingID != nil }

    @ObservationIgnored private var connection: SheetConnection?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var session: URLSession?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var probing = false
    @ObservationIgnored private var demo = false

    private init() {
        #if DEBUG
        if let screen = DemoScreen.current {
            demo = true
            if screen == .sheetOn {
                status = .idle
                spreadsheetName = "Quản lý tài chính"
                lastSuccess = Date()
            }
            return
        }
        #endif

        restore()
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await self.sync() }
        }
        for name in [NoticeStore.didChange, AssetStore.didChange] {
            _ = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { self.schedule() }
            }
        }
        // The store may open after the first activation notification.
        if UIApplication.shared.applicationState == .active {
            Task { await self.sync() }
        }
    }

    private func restore() {
        do {
            guard let saved = try SavedSheet.read() else { return }
            guard let target = SheetConnection(code: saved.code) else { throw SheetSyncError.invalidCode }
            waitingID = saved.waitingID
            try checkCompletedRestore(for: target, name: saved.name)
            connection = target
            spreadsheetName = saved.name
            lastSuccess = saved.date
            status = .idle
        } catch {
            status = .failed(SheetSyncError.keychain.localizedDescription)
        }
    }

    private func checkCompletedRestore(for target: SheetConnection, name: String) throws {
        guard let waitingID else { return }
        if try !SheetRestore.waiting(waitingID, completed: RestoreFiles.completedConnection()) {
            try RestoreFiles.allowSheet(target.url)
            // Another restore may follow before the next sync, so forget the wait now.
            try SavedSheet(code: target.url.absoluteString + "#" + target.token, name: name, date: nil).save()
            self.waitingID = nil
        }
    }

    private func schedule() {
        guard !waitingForRestore, connection != nil || session != nil else { return }
        debounce?.cancel()
        debounce = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            debounce = nil
            await sync()
        }
    }

    func connect(code: String) async throws {
        guard !demo, let target = SheetConnection(code: code) else { throw SheetSyncError.invalidCode }
        guard session == nil, !BackupStore.shared.isWorking else { throw SheetSyncError.busy }
        guard !waitingForRestore else { throw SheetSyncError.waiting }
        try await send(to: target)
    }

    func startFresh() async throws {
        guard waitingForRestore, let connection, let name = spreadsheetName,
              !BackupStore.shared.isWorking, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
        try RestoreFiles.allowSheet(connection.url)
        try SavedSheet(code: connection.url.absoluteString + "#" + connection.token, name: name, date: nil).save()
        waitingID = nil
        try await send(to: connection)
    }

    func disconnect() throws {
        guard !BackupStore.shared.isWorking, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
        if !demo {
            try SavedSheet.remove()
            BackupStore.shared.resetHistory()
        }
        waitingID = nil
        debounce?.cancel()
        pending = false
        session?.invalidateAndCancel()
        connection = nil
        spreadsheetName = nil
        lastSuccess = nil
        status = .disconnected
    }

    func sync() async {
        guard !demo else { return }
        if session != nil {
            pending = true
            return
        }
        if connection == nil { restore() }
        do { if let connection, let name = spreadsheetName { try checkCompletedRestore(for: connection, name: name) } }
        catch {
            status = .failed(BackupError.storage.localizedDescription)
            return
        }
        guard let connection, !waitingForRestore else { return }
        try? await send(to: connection)
    }

    // Give Shortcuts a brief head start on the upload. Never wait for a network timeout.
    func syncAfterCapture() async {
        guard status != .disconnected else { return }
        let grace = Task { try await Task.sleep(for: .seconds(2)) }
        Task {
            await sync()
            grace.cancel()
        }
        _ = try? await grace.value
    }

    private func makeClient() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = sheetTimeout
        config.timeoutIntervalForResource = sheetTimeout
        return URLSession(configuration: config)
    }

    static func hasLocalData(in context: ModelContext) throws -> Bool {
        if try context.fetchCount(FetchDescriptor<StoredNotice>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredGoldTrade>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredCredit>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredBudget>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredCategoryRule>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredIgnoredGap>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredRecurring>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredSummaryPreference>()) > 0 { return true }
        let assets = try context.fetch(FetchDescriptor<StoredAsset>(sortBy: [SortDescriptor(\.sortOrder)]))
        guard !assets.isEmpty else { return false }
        // Wallet loading creates empty cards even on the very first launch.
        let seeds = AssetStore.initialCards()
        return assets.count != seeds.count || zip(assets, seeds).contains { asset, seed in
            asset.amount != 0 || asset.updatedAt != nil || asset.holdingsData != nil || asset.usesGoldTrades ||
            asset.name != seed.name || asset.isAutomatic != seed.isAutomatic ||
            asset.sortOrder != seed.sortOrder || asset.colorIndex != seed.colorIndex
        }
    }

    private func send(to target: SheetConnection, probeOnly: Bool = false) async throws {
        guard session == nil, !waitingForRestore, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
        if !probeOnly { debounce?.cancel() }
        let client = makeClient()
        session = client
        status = .syncing
        defer {
            client.finishTasksAndInvalidate()
            session = nil
            if pending {
                pending = false
                Task { await self.sync() }
            }
        }

        do {
            let context = try NoticeStore.container().mainContext
            let code = target.url.absoluteString + "#" + target.token
            let sameConnection = connection?.url == target.url && connection?.token == target.token
            // Ask before the first write, even if a few notices arrived before connecting.
            if try !RestoreFiles.allowsSheet(target.url) {
                probing = true
                defer { probing = false }
                let probe = BackupRequest(action: "list", token: target.token)
                let result = try await post(probe, to: target.url, using: client)
                guard status == .syncing, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
                guard result.ok else { throw SheetSyncError.refused(result.code) }
                guard (result.version ?? 0) >= 3, let copies = result.copies,
                      let hasBackups = result.hasBackups, let hasData = result.hasData else { throw SheetSyncError.outdated }
                if SheetRestore.shouldWait(hasBackups: copies.hasEntries || hasBackups, hasData: hasData) {
                    let id = UUID()
                    let name = result.spreadsheetName ?? "Google Sheet"
                    try SavedSheet(code: code, name: name, date: nil, waitingID: id).save()
                    BackupStore.shared.resetHistory()
                    waitingID = id
                    connection = target
                    spreadsheetName = name
                    lastSuccess = nil
                    status = .idle
                    return
                }
                try RestoreFiles.allowSheet(target.url)
            }
            if probeOnly {
                status = .idle
                return
            }
            let payload = try snapshot(in: context, token: target.token)
            let reply = try await post(payload, to: target.url, using: client)
            guard reply.ok else { throw SheetSyncError.refused(reply.code) }
            guard (reply.version ?? 0) >= 3 else { throw SheetSyncError.outdated }
            guard let name = reply.spreadsheetName else { throw SheetSyncError.response }
            guard status == .syncing, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.network }
            let date = Date()
            try SavedSheet(code: code, name: name, date: date).save()
            if !sameConnection { BackupStore.shared.resetHistory() }
            connection = target
            spreadsheetName = name
            lastSuccess = date
            status = .idle
            if UIApplication.shared.applicationState == .active {
                Task { await BackupStore.shared.backUpIfNeeded() }
            }
        } catch {
            let failure = error as? SheetSyncError ?? .localData
            if status == .syncing {
                status = connection == nil ? .disconnected : .failed(failure.localizedDescription)
            }
            throw failure
        }
    }

    private func snapshot(in context: ModelContext, token: String) throws -> SheetPayload {
        let records = try context.fetch(FetchDescriptor<StoredNotice>(sortBy: [SortDescriptor(\.receivedAt)]))
        let assets = try AssetStore.sheetAssets(in: context)
        let credits = try CreditStore.sheetCredits(in: context)
        let gold = try GoldTradeStore.sheetGold(in: context)
        // Keep sending every deletion, including when switching spreadsheets.
        let deleted = try context.fetch(FetchDescriptor<PendingSheetDeletion>()).map(\.syncID)
        let rows = records.map { record in
            let id = record.syncID ?? UUID().uuidString
            if record.syncID == nil { record.syncID = id }
            let notice = NoticeSnapshot(record)
            return SheetNotice(id: id, bank: notice.sourceName, item: notice.ledgerItem,
                               memo: notice.memo, category: notice.categoryName)
        }
        try save(context)
        return SheetPayload(token: token, notices: rows, assets: assets, deletedIDs: deleted,
                            timeZone: LedgerFormat.calendar.timeZone.identifier, gold: gold, credits: credits)
    }

    private func save(_ context: ModelContext) throws {
        do { try NoticeStore.save(context) } catch {
            context.rollback()
            throw SheetSyncError.localData
        }
    }

    struct BackupRequest: Encodable {
        let action: String
        var id: String?
        var index: Int?
        var bytes: Int?
        var appVersion: String?
        var chunk: String?
        var token: String?
    }

    struct Reply: Decodable {
        let ok: Bool
        let version: Int?
        let code: String?
        let spreadsheetName: String?
        let copies: BackupCopies?
        let hasBackups: Bool?
        let hasData: Bool?
        let chunk: String?
    }

    var backupConnection: SheetConnection? { demo ? nil : connection }

    // A manual backup can be the first write from this store.
    func prepareBackup(on target: SheetConnection) async throws {
        guard !waitingForRestore else { throw SheetSyncError.waiting }
        if try !RestoreFiles.allowsSheet(target.url) {
            try await send(to: target, probeOnly: true)
            guard !waitingForRestore else { throw SheetSyncError.waiting }
        }
    }

    func backup(_ request: BackupRequest, on target: SheetConnection) async throws -> Reply {
        if request.action == "save" {
            guard !waitingForRestore else { throw SheetSyncError.waiting }
            guard !probing else { throw SheetSyncError.busy }
        }
        func connected() -> Bool {
            !demo && connection?.url == target.url && connection?.token == target.token
                && !BackupStore.shared.restorePending
        }
        guard connected() else { throw BackupError.notConnected }
        let client = makeClient()
        defer { client.finishTasksAndInvalidate() }
        var payload = request
        payload.token = target.token
        let reply = try await post(payload, to: target.url, using: client)
        guard connected() else { throw BackupError.notConnected }
        // Pre-action scripts reject the missing sync arrays with an unversioned data error.
        if (reply.ok || reply.code == "data"), (reply.version ?? 0) < 3 { throw SheetSyncError.outdated }
        if reply.code == "full" { throw BackupError.sheetFull }
        guard reply.ok else { throw SheetSyncError.refused(reply.code) }
        return reply
    }

    private func post(_ payload: some Encodable, to url: URL, using client: URLSession) async throws -> Reply {
        var request = URLRequest(url: url, timeoutInterval: sheetTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        let limit = 128 * 1024
        do {
            let (bytes, reply) = try await client.bytes(for: request, delegate: SheetRedirect())
            defer { bytes.task.cancel() }
            guard let response = reply as? HTTPURLResponse else { throw SheetSyncError.response }
            if let location = response.value(forHTTPHeaderField: "Location"),
               URL(string: location, relativeTo: response.url)?.host == "accounts.google.com" {
                throw SheetSyncError.access
            }
            guard (200..<300).contains(response.statusCode), response.expectedContentLength <= Int64(limit)
            else { throw SheetSyncError.response }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw SheetSyncError.response }
                data.append(byte)
            }
            guard let decoded = try? JSONDecoder().decode(Reply.self, from: data) else { throw SheetSyncError.response }
            return decoded
        } catch let error as SheetSyncError { throw error }
        catch { throw SheetSyncError.network }
    }
}

private final class SheetRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, url.scheme == "https", url.host == "script.googleusercontent.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return URLRequest(url: url, timeoutInterval: sheetTimeout) // Fetch the reply without replaying the POST.
    }
}

private struct SavedSheet: Codable {
    let code: String
    let name: String
    let date: Date?
    var waitingID: UUID? = nil

    // A keychain item can survive uninstall. Only this installation can opt in.
    private static let connectedKey = "CashManagement.GoogleSheet.connected"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "CashManagement.GoogleSheet",
         kSecAttrAccount as String: "connection"]
    }

    static func read() throws -> SavedSheet? {
        guard UserDefaults.standard.bool(forKey: connectedKey) else { return nil }
        var search = query
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { throw SheetSyncError.keychain }
        return saved
    }

    func save() throws {
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(self),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            let item = Self.query.merging(values) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SheetSyncError.keychain }
        UserDefaults.standard.set(true, forKey: Self.connectedKey)
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SheetSyncError.keychain }
        UserDefaults.standard.removeObject(forKey: connectedKey)
    }
}
