import CashCore
import Foundation
import Observation
import Security
import SwiftData
import UIKit

private let sheetTimeout: TimeInterval = 60

enum SheetSyncError: LocalizedError {
    case syncOn, stale, epoch, syncLayout, syncFull, password, weakPassword, confirmation, unsaved, interrupted
    case notConnected, turnOff, disconnectFirst, syncData(String)
    case invalidCode, busy, waiting, keychain, localData, network, access, response, outdated, refused(String?)

    var errorDescription: String? {
        switch self {
        case .syncOn: return "Google Sheet đã bật đồng bộ giữa các máy. Hãy tham gia để tiếp tục."
        case .stale: return "Google Sheet đang bận đồng bộ với máy khác. Hãy thử lại sau."
        case .epoch: return "Phiên đồng bộ đã thay đổi. Hãy tham gia lại trên máy này."
        case .syncLayout: return "Trang Đồng bộ bị hỏng hoặc đã bị xóa. Hãy kiểm tra dữ liệu rồi chọn “Dùng dữ liệu của máy này cho mọi máy”."
        case .syncFull: return "Nhật ký đồng bộ đã đầy. Hãy chọn “Dùng dữ liệu của máy này cho mọi máy” để tạo phiên mới."
        case .password: return "Mật khẩu không đúng."
        case .weakPassword: return "Hãy dùng mật khẩu có ít nhất 8 ký tự."
        case .confirmation: return "Hãy xác nhận thay thế dữ liệu trên máy này bằng dữ liệu từ Google Sheet."
        case .unsaved: return "Có thay đổi chưa lưu. Ứng dụng sẽ thử đồng bộ lại sau."
        case .interrupted: return "Phiên đồng bộ chưa được tạo. Hãy thử bật lại."
        case .notConnected: return "Hãy kết nối Google Sheet trước khi đồng bộ giữa các máy."
        case .disconnectFirst: return "Hãy tắt đồng bộ giữa các máy trước khi đổi kết nối Google Sheet."
        case .turnOff: return "Hãy tắt đồng bộ giữa các máy trên máy này trước khi khôi phục dữ liệu."
        case .syncData(let message): return message
        case .invalidCode: return "Mã kết nối không hợp lệ. Hãy sao chép lại cả ô."
        case .waiting: return "Hãy khôi phục bản sao lưu hoặc chọn bắt đầu mới trước khi đồng bộ."
        case .busy: return "Đang đồng bộ. Hãy thử lại sau."
        case .keychain: return "Không truy cập được chuỗi khóa. Hãy mở khóa máy rồi thử lại."
        case .localData: return "Không cập nhật được dữ liệu trên máy."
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
    typealias Transport = @MainActor (any Encodable) async throws -> Reply
    let keys = SyncKeys()
    @ObservationIgnored lazy var device = DeviceSync(sheet: self)
    @ObservationIgnored private var transport: Transport?
    @ObservationIgnored private var container: ModelContainer?

    func ensureWritable() throws {
        guard try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
    }

    func store() throws -> ModelContext {
        if let container { return container.mainContext }
        return try NoticeStore.container().mainContext
    }

    #if DEBUG
    init(store: ModelContainer, transport: @escaping Transport) {
        self.container = store
        self.transport = transport
        connection = SheetConnection(code: "https://script.google.com/macros/s/demo/exec#" + UUID().uuidString)
        status = .idle
    }
    #endif
    enum Status: Equatable { case disconnected, idle, syncing, failed(String) }

    private(set) var status: Status = .disconnected
    private(set) var spreadsheetName: String?
    private(set) var lastSuccess: Date?
    private(set) var waitingID: UUID?
    var waitingForRestore: Bool { waitingID != nil }

    @ObservationIgnored private var connection: SheetConnection?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var session: URLSession?
    private enum Round { case poll, full }
    @ObservationIgnored private var pending: Round?
    @ObservationIgnored private var syncHolders = Set<UUID>()
    @ObservationIgnored private var lastPoll: ContinuousClock.Instant?
    @ObservationIgnored private var probing = false
    @ObservationIgnored private var demo = false

    private init() {
        #if DEBUG
        if let screen = DemoScreen.current {
            demo = true
            if [DemoScreen.sheetOn, .syncOff, .syncOn, .syncJoin, .syncAgain, .syncFailed,
                .syncUpdate, .syncDamaged, .syncTakeOver, .syncProgress].contains(screen) {
                status = .idle
                spreadsheetName = "Quản lý tài chính"
                lastSuccess = Date()
            }
            return
        }
        #endif

        restore()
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

    private var needsRejoin: Bool {
        guard let stored = try? StoredSyncState.read(in: store()) else { return false }
        // An interrupted take-over must first find out whether its history won.
        return stored.again && stored.starting == nil
    }

    func schedule() {
        guard !waitingForRestore, connection != nil || session != nil, !needsRejoin else { return }
        debounce?.cancel()
        guard !deferIfHeld() else { return }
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
        try await send(to: target, connecting: true)
    }

    func startFresh() async throws {
        guard waitingForRestore, let connection, let name = spreadsheetName,
              !BackupStore.shared.isWorking, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
        try RestoreFiles.allowSheet(connection.url)
        try SavedSheet(code: connection.url.absoluteString + "#" + connection.token, name: name, date: nil).save()
        waitingID = nil
        try await send(to: connection)
    }

    func leaveSync() throws {
        guard !demo, session == nil, !BackupStore.shared.isWorking,
              try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
        try device.forget(disconnecting: false)
        pending = nil
        debounce?.cancel()
        status = .idle
    }

    func disconnect() throws {
        guard !BackupStore.shared.isWorking, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
        guard session == nil else { throw SheetSyncError.busy }
        if !demo {
            try device.forget(disconnecting: true)
            if transport == nil { try SavedSheet.remove() }
            BackupStore.shared.resetHistory()
        }
        waitingID = nil
        debounce?.cancel()
        pending = nil
        session?.invalidateAndCancel()
        connection = nil
        spreadsheetName = nil
        lastSuccess = nil
        status = .disconnected
    }

    var syncHeld: Bool { !syncHolders.isEmpty }

    @discardableResult
    func setSyncHold(_ token: UUID, active: Bool) -> Task<Void, Never>? {
        if active {
            syncHolders.insert(token)
            return nil
        }
        guard syncHolders.remove(token) != nil, !syncHeld else { return nil }
        return resumePending()
    }

    func deferIfHeld(poll: Bool = false) -> Bool {
        guard syncHeld && device.isOn else { return false }
        if !poll || pending == nil { pending = poll ? .poll : .full }
        return true
    }

    @discardableResult
    private func resumePending() -> Task<Void, Never>? {
        guard let round = pending, session == nil, !(syncHeld && device.isOn) else { return nil }
        pending = nil
        guard !needsRejoin else { return nil }
        return Task {
            switch round {
            case .poll: _ = try? await self.perform(.poll)
            case .full: await self.sync()
            }
        }
    }

    func sync() async {
        guard !demo, !needsRejoin, !deferIfHeld() else { return }
        if session != nil {
            pending = .full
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

    func perform(_ operation: DeviceSync.Operation) async throws {
        if case .poll = operation {
            if needsRejoin || deferIfHeld(poll: true) { return }
        } else if syncHeld { throw SheetSyncError.busy }
        guard !demo, let connection else { throw SheetSyncError.notConnected }
        guard !waitingForRestore else { throw SheetSyncError.waiting }
        guard !BackupStore.shared.isWorking else { throw SheetSyncError.busy }
        try await send(to: connection, operation: operation)
    }

    func refreshIfActive() async {
        guard device.isOn else { return }
        await sync()
    }

    func poll() async {
        guard !demo, session == nil, device.isOn, !needsRejoin else { return }
        // Multiple active iPad windows share one poll interval.
        let now = ContinuousClock.Instant.now
        if let lastPoll, lastPoll.duration(to: now) < .seconds(60) { return }
        lastPoll = now
        try? await perform(.poll)
    }

    // Give Shortcuts a brief head start on the upload. Never wait for a network timeout.
    func syncAfterCapture() async {
        guard status != .disconnected, !needsRejoin else { return }
        debounce?.cancel()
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

    static func hasLocalData(in context: ModelContext, forBackup: Bool = false) throws -> Bool {
        if try context.fetchCount(FetchDescriptor<StoredNotice>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredGoldTrade>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredCapital>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredAssetChange>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredCredit>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredBudget>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredCategoryRule>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredIgnoredGap>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredRecurring>()) > 0 ||
            context.fetchCount(FetchDescriptor<StoredSummaryPreference>()) > 0 { return true }
        if !forBackup {
            let today = LedgerFormat.vietnamCalendar.startOfDay(for: Date())
            if try context.fetchCount(FetchDescriptor<StoredCategory>()) > 0 ||
                context.fetchCount(FetchDescriptor<DailyTotal>(predicate: #Predicate { $0.day < today })) > 0 {
                return true
            }
        }
        let assets = try context.fetch(FetchDescriptor<StoredAsset>(sortBy: [SortDescriptor(\.sortOrder)]))
        guard !assets.isEmpty else { return false }
        // Wallet loading creates empty cards even on the very first launch.
        let seeds = AssetStore.initialCards()
        return assets.count != seeds.count || zip(assets, seeds).contains { asset, seed in
            asset.amount != 0 || asset.updatedAt != nil || asset.holdingsData != nil || asset.usesGoldTrades ||
            asset.name != seed.name || asset.isAutomatic != seed.isAutomatic || (!forBackup && asset.walletRole != seed.walletRole) ||
            asset.sortOrder != seed.sortOrder || asset.colorIndex != seed.colorIndex
        }
    }

    private func send(to target: SheetConnection, probeOnly: Bool = false, connecting: Bool = false,
                      operation: DeviceSync.Operation = .sync) async throws {
        guard session == nil, !waitingForRestore, try !BackupStore.shared.captureBlocked else { throw SheetSyncError.busy }
        if case .sync = operation, !probeOnly { debounce?.cancel() }
        let client = makeClient()
        session = client
        status = .syncing
        defer {
            client.finishTasksAndInvalidate()
            session = nil
            resumePending()
        }
        let code = target.url.absoluteString + "#" + target.token
        let same = connection?.url == target.url && connection?.token == target.token
        func remember(_ name: String, date: Date?, waiting: UUID? = nil) throws {
            if transport == nil {
                try SavedSheet(code: code, name: name, date: date, waitingID: waiting).save()
                if !same { BackupStore.shared.resetHistory() }
            }
            connection = target
            spreadsheetName = name
            lastSuccess = date
            waitingID = waiting
            status = .idle
        }
        let request: Transport = { [self] payload in
            try Task.checkCancellation()
            try ensureWritable()
            let body: any Encodable
            if var command = payload as? SyncRequest {
                command.token = target.token
                body = command
            } else { body = payload }
            let reply: Reply
            if let transport { reply = try await transport(body) }
            else { reply = try await post(body, to: target.url, using: client) }
            try Task.checkCancellation()
            try ensureWritable()
            if !reply.ok {
                switch reply.code {
                case "syncOn": throw SheetSyncError.syncOn
                case "epoch": throw SheetSyncError.epoch
                case "stale": throw SheetSyncError.stale
                case "syncLayout": throw SheetSyncError.syncLayout
                case "syncFull": throw SheetSyncError.syncFull
                case "data" where (reply.version ?? 0) < 4 && payload is SyncRequest: throw SheetSyncError.outdated
                default: throw SheetSyncError.refused(reply.code)
                }
            }
            let minimum = payload is SyncRequest || payload is VisibleWrite ? 4 : 3
            guard (reply.version ?? 0) >= minimum else { throw SheetSyncError.outdated }
            return reply
        }
        do {
            let context = try store()
            let stored = try StoredSyncState.read(in: context)
            let active = stored?.epoch != nil || stored?.starting != nil
            if active && !same { throw SheetSyncError.disconnectFirst }
            if active && connecting && deferIfHeld() { throw SheetSyncError.busy }
            var ordinary = false
            if case .sync = operation { ordinary = true }
            if case .poll = operation, !active { status = .idle; return }
            if !active && (ordinary || probeOnly) {
                let known = transport == nil ? try RestoreFiles.allowsSheet(target.url) : !connecting
                if !known || connecting || stored?.history == true {
                    probing = true
                    defer { probing = false }
                    let hadHistory = stored?.history == true && connection?.url == target.url
                    let result: Reply
                    do { result = try await request(SyncRequest(action: "syncInfo")) }
                    catch SheetSyncError.outdated where !hadHistory {
                        result = try await request(BackupRequest(action: "list", token: target.token))
                        guard result.copies != nil else { throw SheetSyncError.outdated }
                    } catch SheetSyncError.refused(let code) where hadHistory && (code == "data" || code == nil) {
                        throw SheetSyncError.outdated
                    }
                    let name = result.spreadsheetName ?? "Google Sheet"
                    let version = result.version ?? 0
                    let history = result.sync != nil
                    guard let backups = result.hasBackups, let data = result.hasData else { throw SheetSyncError.response }
                    if history {
                        try remember(name, date: same ? lastSuccess : nil)
                        try device.discovered(version: version, epoch: result.sync?.epoch, in: context)
                        if result.sync?.damaged == true { throw SheetSyncError.syncLayout }
                        if !connecting { throw SheetSyncError.syncOn }
                        return
                    }
                    if !known && SheetRestore.shouldWait(hasBackups: backups || result.copies?.hasEntries == true,
                                                         hasData: data) {
                        try remember(name, date: nil, waiting: UUID())
                        try device.discovered(version: version, epoch: nil, in: context)
                        return
                    }
                    if !known && transport == nil { try RestoreFiles.allowSheet(target.url) }
                    if same { try device.discovered(version: version, epoch: nil, in: context) }
                }
            }
            if probeOnly {
                status = .idle
                return
            }
            let reply: Reply
            if active || !ordinary {
                let result = try await device.run(operation, in: context, token: target.token, send: request)
                if !active && device.isOn && transport == nil { try RestoreFiles.allowSheet(target.url) }
                guard let result else { status = .idle; return }
                reply = result
            } else {
                reply = try await request(Self.snapshot(in: context, token: target.token))
            }
            guard let name = reply.spreadsheetName else { throw SheetSyncError.response }
            try remember(name, date: Date())
            if !active && ordinary {
                try device.discovered(version: reply.version ?? 0, epoch: nil, in: context)
            }
            if transport == nil && UIApplication.shared.applicationState == .active {
                Task { await BackupStore.shared.backUpIfNeeded() }
            }
        } catch SheetSyncError.unsaved where connection?.url == target.url {
            status = .idle
            device.reload()
            if transport == nil { schedule() }
            throw SheetSyncError.unsaved
        } catch SheetSyncError.busy where syncHeld {
            status = .idle
            device.reload()
            throw SheetSyncError.busy
        } catch is CancellationError {
            status = connection == nil ? .disconnected : .idle
            device.reload()
            throw SheetSyncError.network
        } catch {
            let failure: SheetSyncError
            if let error = error as? SheetSyncError { failure = error }
            else if let error = error as? SyncError { failure = .syncData(error.localizedDescription) }
            else { failure = .localData }
            status = connection == nil ? .disconnected : .failed(failure.localizedDescription)
            if let context = try? store(), connection != nil, same || connection?.url == target.url {
                device.failed(failure, in: context)
            }
            throw failure
        }
    }

    static func snapshot(in context: ModelContext, token: String, complete: Bool = false) throws -> SheetPayload {
        guard !context.hasChanges else { throw SheetSyncError.unsaved }
        let records = try context.fetch(FetchDescriptor<StoredNotice>(sortBy: [SortDescriptor(\.receivedAt)]))
        let assets = try AssetStore.sheetAssets(in: context)
        let credits = try CreditStore.sheetCredits(in: context)
        var gold = try GoldTradeStore.sheetGold(in: context)
        if complete && gold == nil { gold = try SheetGold(trades: [], prices: [:], deletedIDs: []) }
        // Keep sending every deletion, including when switching spreadsheets.
        let deleted = try context.fetch(FetchDescriptor<PendingSheetDeletion>()).map(\.syncID)
        let rows = records.map { record in
            let id = record.syncID ?? UUID().uuidString
            if record.syncID == nil { record.syncID = id }
            let notice = NoticeSnapshot(record)
            return SheetNotice(id: id, bank: notice.sourceName, item: notice.ledgerItem,
                               memo: notice.memo, category: notice.categoryName)
        }
        do { try AfterSave.saveOnly(context) }
        catch { throw SheetSyncError.localData }
        return SheetPayload(token: token, notices: rows, assets: assets, deletedIDs: deleted,
                            timeZone: LedgerFormat.calendar.timeZone.identifier, gold: gold, credits: credits)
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
        let sync: SyncInfo?
        let head: Int?
        let more: Bool?
        let rows: [PulledRow]?
    }

    var backupConnection: SheetConnection? { demo ? nil : connection }

    /// What the setup tab of the spreadsheet shows. It gives access to the spreadsheet: never display or log it.
    var connectionCode: String? {
        guard !demo, !waitingForRestore, let connection else { return nil }
        return connection.url.absoluteString + "#" + connection.token
    }

    // A manual backup can be the first write from this store.
    func prepareBackup(on target: SheetConnection) async throws {
        if device.historyFound && !device.isOn { throw SheetSyncError.syncOn }
        guard !waitingForRestore else { throw SheetSyncError.waiting }
        if device.isOn { return }
        if try !RestoreFiles.allowsSheet(target.url) {
            try await send(to: target, probeOnly: true)
            guard !waitingForRestore else { throw SheetSyncError.waiting }
        }
    }

    func backup(_ request: BackupRequest, on target: SheetConnection) async throws -> Reply {
        if request.action == "save" {
            if device.historyFound && !device.isOn { throw SheetSyncError.syncOn }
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
        let limit = (payload as? SyncRequest)?.action == "syncPull" ? 2 * 1024 * 1024 : 128 * 1024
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
