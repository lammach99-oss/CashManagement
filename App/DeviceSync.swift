import CashCore
import Foundation
import Observation
import SwiftData

struct SyncInfo: Decodable {
    let epoch: String
    let salt: String?
    let check: String?
    let format: Int?
    let head: Int?
    let damaged: Bool?
}

struct PulledRow: Decodable {
    let sequence: Int
    let uploadID: String
    let body: String

    init(from decoder: Decoder) throws {
        var row = try decoder.unkeyedContainer()
        sequence = try row.decode(Int.self)
        uploadID = try row.decode(String.self)
        body = try row.decode(String.self)
        guard row.isAtEnd, !uploadID.isEmpty else { throw SyncError.invalidPage }
    }
}

struct SyncRequest: Encodable {
    let action: String
    var epoch: String?
    var after: Int?
    var id: String?
    var offset: Int?
    var done: Bool?
    var rows: [String]?
    var start: StartHistory?
    var token: String?
}

struct StartHistory: Encodable {
    let epoch: String
    let salt: String
    let check: String
    let replacing: String?

    enum CodingKeys: String, CodingKey { case epoch, salt, check, replacing }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(epoch, forKey: .epoch)
        try values.encode(salt, forKey: .salt)
        try values.encode(check, forKey: .check)
        try values.encode(replacing, forKey: .replacing)
    }
}

struct VisibleWrite: Encodable {
    let payload: SheetPayload
    let epoch: String
    let cursor: Int

    enum CodingKeys: String, CodingKey { case sync }
    enum Position: String, CodingKey { case epoch, cursor }
    func encode(to encoder: Encoder) throws {
        try payload.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        var sync = values.nestedContainer(keyedBy: Position.self, forKey: .sync)
        try sync.encode(epoch, forKey: .epoch)
        try sync.encode(cursor, forKey: .cursor)
    }
}

@MainActor @Observable
final class DeviceSync {
    static var shared: DeviceSync { SheetSync.shared.device }

    enum State: Equatable {
        case off, needsUpdate, notConnected, available, join
        case joining(done: Int, total: Int), uploading(done: Int, total: Int)
        case on(lastSuccess: Date?), joinAgain, failed(String)
    }

    private(set) var state: State = .off
    private(set) var isOn = false
    private(set) var historyFound = false
    private(set) var historyEpoch: String?
    private(set) var message: String?
    private(set) var lastSuccess: Date?
    var hasLocalData: Bool {
        _ = AfterSave.revision
        return (try? SheetSync.hasLocalData(in: sheet.store())) ?? true
    }

    enum Operation {
        case sync, poll, turnOn(String), join(String, Bool), prepareTakeOver, takeOver(String)
    }

    private var preparedEpoch: String?
    private unowned let sheet: SheetSync
    private var keys: SyncKeys { sheet.keys }

    init(sheet: SheetSync) {
        self.sheet = sheet
        #if DEBUG
        if let demo = DemoScreen.current, demo != .syncCheck {
            switch demo {
            case .syncOff: state = .available
            case .syncOn, .syncTakeOver:
                isOn = true
                lastSuccess = Date()
                state = .on(lastSuccess: lastSuccess)
            case .syncJoin: state = .join
            case .syncUpdate: isOn = true; state = .needsUpdate
            case .syncDamaged: isOn = true; state = .failed(SheetSyncError.syncLayout.localizedDescription)
            case .syncProgress: state = .joining(done: 40, total: 120)
            case .syncAgain: isOn = true; state = .joinAgain
            case .syncFailed: isOn = true; state = .failed(SheetSyncError.network.localizedDescription)
            default: state = .notConnected
            }
            historyFound = isOn || state == .join || demo == .syncProgress
            return
        }
        #endif
        reload()
    }

    func reload() {
        do {
            let stored = try StoredSyncState.read(in: sheet.store())
            display(stored)
        } catch { state = .failed(SheetSyncError.localData.localizedDescription) }
    }

    func turnOn(password: String) async throws { try await sheet.perform(.turnOn(password)) }
    func join(password: String, replacingLocalData: Bool) async throws {
        try await sheet.perform(.join(password, replacingLocalData))
    }
    func prepareTakeOver() async throws { try await sheet.perform(.prepareTakeOver) }
    func takeOver(password: String) async throws { try await sheet.perform(.takeOver(password)) }
    func syncNow() async throws { try await sheet.perform(.sync) }
    func leave() throws { try sheet.leaveSync() }

    func retry() async throws {
        if case .failed = state, historyFound {
            let context = try sheet.store()
            if let stored = try StoredSyncState.read(in: context), stored.starting == nil, !isOn || stored.again {
                try save(context) { stored.failure = nil }
                display(stored)
                return
            }
        }
        try await syncNow()
    }

    func dismissMessage() {
        message = nil
        guard let context = try? sheet.store(), let stored = try? StoredSyncState.read(in: context) else { return }
        try? save(context) { stored.message = nil }
    }

    private func display(_ stored: StoredSyncState?) {
        isOn = stored?.epoch != nil || stored?.starting != nil
        historyFound = stored?.history == true
        if !historyFound { historyEpoch = nil }
        else if let epoch = stored?.epoch, stored?.again != true { historyEpoch = epoch }
        lastSuccess = stored?.lastSuccess
        message = stored?.message
        if sheet.status == .disconnected { state = .notConnected }
        else if (isOn || historyFound) && (stored?.version ?? 4) < 4 { state = .needsUpdate }
        else if let failure = stored?.failure { state = .failed(failure) }
        else if stored?.starting != nil { state = .failed(SheetSyncError.interrupted.localizedDescription) }
        else if stored?.again == true { state = .joinAgain }
        else if isOn { state = .on(lastSuccess: lastSuccess) }
        else if historyFound { state = .join }
        else if sheet.waitingForRestore || stored?.version == nil { state = .off }
        else if (stored?.version ?? 0) < 4 { state = .needsUpdate }
        else { state = .available }
    }

    private func save<T>(_ context: ModelContext, _ body: () throws -> T) throws -> T {
        try sheet.ensureWritable()
        guard !context.hasChanges else { throw SheetSyncError.unsaved }
        do {
            let result = try body()
            if context.hasChanges { try context.save() }
            return result
        } catch {
            context.rollback()
            throw error
        }
    }

    func forget(disconnecting: Bool) throws {
        let context = try sheet.store()
        let old = try StoredSyncState.read(in: context)
        let replacement = StoredSyncState()
        replacement.history = old?.history == true || old?.epoch != nil || old?.starting != nil
        replacement.version = old?.version
        try save(context) {
            try StoredSyncState.clear(in: context)
            if !disconnecting { context.insert(replacement) }
        }
        preparedEpoch = nil
        display(disconnecting ? nil : replacement)
        if disconnecting { state = .notConnected }
        try keys.remove()
    }

    func discovered(version: Int, epoch: String?, in context: ModelContext) throws {
        let history = epoch != nil
        let stored = try StoredSyncState.read(in: context) ?? StoredSyncState()
        if stored.version != version || stored.history != history || stored.failure != nil {
            try save(context) {
                if stored.modelContext == nil { context.insert(stored) }
                stored.version = version
                stored.history = history
                stored.failure = nil
            }
        }
        historyEpoch = epoch
        display(stored)
    }

    func failed(_ error: SheetSyncError, in context: ModelContext) {
        let stored = try? StoredSyncState.read(in: context)
        display(stored)
        switch error {
        case .epoch, .syncOn:
            let row = stored ?? StoredSyncState()
            try? save(context) {
                if row.modelContext == nil { context.insert(row) }
                row.history = true
                row.again = row.epoch != nil
                row.failure = nil
            }
            historyFound = true
            if case .epoch = error { historyEpoch = nil }
            if isOn { historyEpoch = nil }
            state = isOn ? .joinAgain : .join
        case .outdated:
            if let stored {
                try? save(context) { stored.version = 3 }
            }
            state = .needsUpdate
        case .password, .confirmation, .weakPassword, .disconnectFirst: break
        default:
            if let stored, stored.failure != error.localizedDescription {
                try? save(context) { stored.failure = error.localizedDescription }
            }
            state = .failed(error.localizedDescription)
        }
    }

    private func reset(_ stored: StoredSyncState, epoch: String) {
        preparedEpoch = nil
        stored.epoch = epoch
        stored.starting = nil
        stored.cursor = 0
        stored.uploadIDs = []
        stored.visiblePending = false
        stored.startID = nil
        stored.again = false
        stored.version = 4
        stored.history = true
        stored.lastSuccess = nil
        stored.message = nil
        stored.failure = nil
    }

    private func join(_ info: SyncInfo, password: String, replace: Bool, before: [SyncRecord], stored: StoredSyncState,
                      context: ModelContext, send: SheetSync.Transport) async throws {
        guard info.damaged != true else { throw SheetSyncError.syncLayout }
        guard info.format == 1, let check = info.check, let encoded = info.salt,
              let head = info.head, let salt = Data(base64Encoded: encoded), salt.count == 16 else {
            throw SheetSyncError.response
        }
        let key = try await Task.detached { try BackupKey.derive(password, salt: salt) }.value
        let cipher = SyncCipher(epoch: info.epoch, key: key)
        try cipher.verify(check)
        guard try replace || !SheetSync.hasLocalData(in: context) else { throw SheetSyncError.confirmation }
        guard !context.hasChanges else { throw SheetSyncError.unsaved }
        state = .joining(done: 0, total: head)
        let page = try await pull(cipher, after: 0, total: head, send: send)
        let current = try await send(SyncRequest(action: "syncInfo")).sync
        guard current?.epoch == info.epoch else { throw SheetSyncError.epoch }
        guard current?.damaged != true else { throw SheetSyncError.syncLayout }
        guard let latest = current?.head, page.cursor >= head, latest >= page.cursor else { throw SheetSyncError.response }
        guard !sheet.syncHeld else { throw SheetSyncError.busy }
        try keys.save(cipher, keeping: stored.epoch)
        try save(context) {
            let records = try SyncRecords(context)
            // A capture or an edit while downloading requires a fresh confirmation.
            guard try SyncMerge.join(local: records.local, remote: before.map(SyncChange.upsert)).apply.isEmpty else {
                throw SheetSyncError.confirmation
            }
            if stored.modelContext == nil { context.insert(stored) }
            reset(stored, epoch: cipher.epoch)
            let plan = try SyncMerge.join(local: records.local, remote: page.changes)
            try records.apply(plan, prior: [], state: stored)
            try replaceBase(plan.base, in: context)
            stored.cursor = page.cursor
            stored.lastSuccess = Date()
        }
        display(stored)
        AfterSave.merged(in: context)
        // The new key is already durable. Only pruning the old key is best effort.
        try? keys.save(cipher)
    }

    private struct Page {
        let cursor: Int
        let own: [SyncChange]
        let changes: [SyncChange]
    }

    private func pull(_ cipher: SyncCipher, after: Int, ownIDs: Set<String> = [], total: Int? = nil,
                      send: SheetSync.Transport) async throws -> Page {
        var pull = SyncPull(after: after)
        var own = [SyncChange](), remote = [SyncChange]()
        repeat {
            let reply = try await send(SyncRequest(action: "syncPull", epoch: cipher.epoch, after: pull.cursor))
            guard let head = reply.head, let more = reply.more, let rows = reply.rows else {
                throw SyncError.invalidPage
            }
            try pull.accept(head: head, more: more, sequences: rows.map(\.sequence))
            for row in rows {
                let change: SyncChange
                do { change = try cipher.open(uploadID: row.uploadID, sequence: row.sequence, body: row.body) }
                catch { throw SheetSyncError.syncLayout }
                if ownIDs.contains(row.uploadID) {
                    guard remote.isEmpty else { throw SyncError.invalidPage }
                    own.append(change)
                } else { remote.append(change) }
            }
            if let total { state = .joining(done: pull.cursor, total: max(total, head)) }
        } while !pull.finished
        return Page(cursor: pull.cursor, own: own, changes: SyncMerge.latest(remote))
    }

    private func baseRows(_ context: ModelContext) throws -> [SyncKey: StoredSyncBase] {
        var rows = [SyncKey: StoredSyncBase]()
        for row in try context.fetch(FetchDescriptor<StoredSyncBase>()) where row.kind != StoredSyncBase.historyMarker {
            guard rows.updateValue(row, forKey: row.key) == nil else { throw SyncError.duplicate(row.key) }
        }
        return rows
    }

    private func replaceBase(_ records: [SyncRecord], in context: ModelContext) throws {
        if records.contains(where: { $0.kind == .assetChange || $0.kind == .assetCapital }) {
            try StoredSyncBase.markHistory(in: context)
        }
        var existing = try baseRows(context)
        for record in records {
            let body = try record.encoded()
            if let row = existing.removeValue(forKey: record.key) {
                if row.body != body { row.body = body }
            } else {
                context.insert(StoredSyncBase(record, body: body))
            }
        }
        for row in existing.values { context.delete(row) }
    }

    private func merge(_ page: Page, stored: StoredSyncState,
                       in context: ModelContext) throws -> [SyncChange] {
        var changed = false
        let upload = try save(context) {
            var base = try baseRows(context).mapValues { row in
                let record = try SyncRecord(decoding: row.body)
                guard row.key == record.key else { throw SyncError.invalidRecord }
                return record
            }
            for change in page.own { base[change.key] = change.record }
            let records = try SyncRecords(context)
            let prior = Array(base.values)
            let plan = try SyncMerge(base: prior, local: records.local, remote: page.changes)
            try records.apply(plan, prior: prior, state: stored)
            changed = context.hasChanges
            // Re-read staged posting changes and detached links before calculating the actual upload.
            let outgoing = changed
                ? try SyncMerge(base: plan.base, local: SyncRecords(context).local, remote: []).upload
                : plan.upload
            if page.cursor != stored.cursor {
                try replaceBase(plan.base, in: context)
                stored.cursor = page.cursor
                stored.uploadIDs = []
                stored.visiblePending = true
            }
            return outgoing
        }
        if changed { AfterSave.merged(in: context) }
        return upload
    }

    #if DEBUG
    func checkMerge(_ remote: [SyncChange], state: StoredSyncState, in context: ModelContext) throws -> [SyncChange] {
        try merge(Page(cursor: remote.count, own: [], changes: remote), stored: state, in: context)
    }
    #endif

    private func upload(_ changes: [SyncChange], start: StartHistory?, cipher: SyncCipher,
                        stored: StoredSyncState, context: ModelContext, send: SheetSync.Transport) async throws {
        guard start != nil || !changes.isEmpty else { return }
        let after = start == nil ? stored.cursor : 0
        guard after >= 0, after <= 100_000 - changes.count else { throw SheetSyncError.syncFull }
        let id = UUID().uuidString
        var bodies = [String]()
        var batches = try SyncUpload.batches(changes) { change in
            let body = try cipher.seal(change, uploadID: id, sequence: after + bodies.count + 1)
            bodies.append(body)
            return body.utf8.count
        }
        if batches.isEmpty { batches.append([]) }
        try save(context) {
            if stored.modelContext == nil { context.insert(stored) }
            if let start {
                stored.starting = start.epoch
                stored.startID = id
            } else { stored.uploadIDs.append(id) }
        }
        var offset = 0
        for batch in batches {
            state = .uploading(done: offset, total: changes.count)
            let end = offset + batch.count
            let done = end == changes.count
            let request = SyncRequest(action: "syncPush", epoch: cipher.epoch, after: after,
                                      id: id, offset: offset, done: done, rows: Array(bodies[offset..<end]), start: start)
            let reply = try await send(request)
            if done && reply.head != after + end { throw SheetSyncError.response }
            offset = end
        }
        try save(context) {
            if start != nil {
                reset(stored, epoch: cipher.epoch)
                try replaceBase(changes.compactMap(\.record), in: context)
            } else {
                if changes.contains(where: { $0.key.kind == .assetChange || $0.key.kind == .assetCapital }) {
                    try StoredSyncBase.markHistory(in: context)
                }
                let existing = try baseRows(context)
                for change in changes {
                    if let record = change.record {
                        let bytes = try record.encoded()
                        if let row = existing[change.key] { row.body = bytes }
                        else { context.insert(StoredSyncBase(record, body: bytes)) }
                    } else if let row = existing[change.key] { context.delete(row) }
                }
            }
            stored.uploadIDs = []
            stored.visiblePending = true
            stored.cursor = after + changes.count
        }
        display(stored)
        if start != nil { try keys.save(cipher) }
    }

    private func start(password: String, replacing: String?, stored: StoredSyncState,
                       context: ModelContext, send: SheetSync.Transport) async throws -> SyncCipher {
        guard password.count >= 8 else { throw SheetSyncError.weakPassword }
        let key = try await Task.detached { try BackupKey.derive(password) }.value
        let cipher = SyncCipher(epoch: UUID().uuidString, key: key)
        let start = try StartHistory(epoch: cipher.epoch, salt: key.salt.base64EncodedString(),
                                     check: cipher.check(), replacing: replacing)
        guard !context.hasChanges else { throw SheetSyncError.unsaved }
        try sheet.ensureWritable()
        _ = try AssetStore.load(in: context)
        try keys.save(cipher, keeping: stored.epoch)
        for attempt in 0...4 {
            let changes = try save(context) {
                try SyncMerge(base: [], local: SyncRecords(context).local, remote: []).upload
            }
            do {
                try await upload(changes, start: start, cipher: cipher, stored: stored, context: context, send: send)
                return cipher
            } catch SheetSyncError.stale {
                let current = try await send(SyncRequest(action: "syncInfo")).sync
                if replacing != nil && current?.epoch != replacing { throw SheetSyncError.epoch }
                guard current?.epoch == replacing, attempt < 4 else { throw SheetSyncError.stale }
            }
        }
        throw SheetSyncError.stale
    }

    // A start is staged behind the previous history. Only the committed header decides which key to use.
    private func recoverStart(_ epoch: String, stored: StoredSyncState, context: ModelContext,
                              send: SheetSync.Transport) async throws {
        let current = try await send(SyncRequest(action: "syncInfo")).sync
        try save(context) {
            if current?.epoch == epoch {
                guard let own = stored.startID else { throw SyncError.invalidRecord }
                try replaceBase([], in: context)
                reset(stored, epoch: epoch)
                stored.uploadIDs = [own]
                stored.visiblePending = true
            } else {
                stored.starting = nil
                stored.startID = nil
                stored.history = current != nil
            }
        }
        display(stored)
    }

    func run(_ operation: Operation, in context: ModelContext, token: String,
             send: SheetSync.Transport) async throws -> SheetSync.Reply? {
        let stored = try StoredSyncState.read(in: context) ?? StoredSyncState()
        display(stored)
        var operation = operation
        if let epoch = stored.starting {
            try await recoverStart(epoch, stored: stored, context: context, send: send)
            if stored.epoch == epoch {
                switch operation {
                case .turnOn: operation = .sync
                default: break
                }
            }
        }
        var poll = false
        let cipher: SyncCipher
        switch operation {
        case .join(let password, let replace):
            guard !context.hasChanges else { throw SheetSyncError.unsaved }
            let before = try SyncRecords(context).local
            guard let info = try await send(SyncRequest(action: "syncInfo")).sync else { throw SheetSyncError.epoch }
            try await join(info, password: password, replace: replace, before: before,
                           stored: stored, context: context, send: send)
            return nil
        case .prepareTakeOver:
            preparedEpoch = nil
            guard let info = try await send(SyncRequest(action: "syncInfo")).sync, !info.epoch.isEmpty else {
                throw SheetSyncError.epoch
            }
            preparedEpoch = info.epoch
            return nil
        case .takeOver(let password):
            let expected = preparedEpoch
            preparedEpoch = nil
            guard let expected, try await send(SyncRequest(action: "syncInfo")).sync?.epoch == expected else {
                throw SheetSyncError.epoch
            }
            cipher = try await start(password: password, replacing: expected, stored: stored,
                                     context: context, send: send)
        case .turnOn(let password):
            let current = try await send(SyncRequest(action: "syncInfo")).sync
            guard current == nil, stored.epoch == nil else { throw SheetSyncError.syncOn }
            cipher = try await start(password: password, replacing: nil, stored: stored,
                                     context: context, send: send)
        case .sync, .poll:
            if case .poll = operation { poll = true }
            guard let epoch = stored.epoch else { throw SheetSyncError.interrupted }
            guard !stored.again else { throw SheetSyncError.epoch }
            cipher = try keys.cipher(for: epoch)
        }
        for attempt in 0...4 {
            do {
                let page = try await pull(cipher, after: stored.cursor, ownIDs: Set(stored.uploadIDs), send: send)
                if poll && attempt == 0 && page.cursor == stored.cursor && !stored.visiblePending { return nil }
                if sheet.deferIfHeld(poll: poll) {
                    display(stored)
                    return nil
                }
                let changes = try merge(page, stored: stored, in: context)
                // A save during upload belongs to the next cycle, including its visible values.
                let snapshot = try SheetSync.snapshot(in: context, token: token, complete: true)
                try await upload(changes, start: nil, cipher: cipher, stored: stored, context: context, send: send)
                if !stored.visiblePending {
                    try save(context) { stored.visiblePending = true }
                }
                let reply = try await send(VisibleWrite(payload: snapshot, epoch: cipher.epoch, cursor: stored.cursor))
                guard reply.spreadsheetName != nil else { throw SheetSyncError.response }
                try save(context) {
                    stored.visiblePending = false
                    stored.lastSuccess = Date()
                    stored.version = 4
                    stored.failure = nil
                }
                display(stored)
                return reply
            } catch SheetSyncError.stale {
                guard attempt < 4 else { throw SheetSyncError.stale }
            }
        }
        throw SheetSyncError.stale
    }
}
