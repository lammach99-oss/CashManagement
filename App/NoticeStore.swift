import CashCore
import CryptoKit
import Foundation
import Security
import SwiftData

enum NoticeError: LocalizedError {
    case openStore, rawSave, resultSave, deletion, restorePending, restoring, sender
    case pageChanged, manualOverlap

    var errorDescription: String? {
        switch self {
        case .pageChanged: return "Danh sách giao dịch đã thay đổi. Hãy kiểm tra lại trước khi lưu."
        case .manualOverlap: return "Ảnh này có thể làm thay đổi giao dịch đã ghi. Chưa lưu. Hãy kiểm tra riêng các giao dịch cùng số tiền."
        case .openStore: return "Không mở được kho dữ liệu trên máy. Hãy mở khóa máy rồi thử lại."
        case .rawSave: return "Không lưu được thông báo gốc. Hãy kiểm tra dung lượng rồi chạy lại tác vụ."
        case .resultSave: return "Đã lưu thông báo gốc. Hãy mở chi tiết trong ứng dụng và chọn Phân tích lại."
        case .sender: return "Không cập nhật được thông tin ví MoMo trên máy này. Hãy mở khóa máy rồi thử lại."
        case .deletion: return "Không xóa được thông báo. Hãy thử lại."
        case .restoring: return "Đang khôi phục dữ liệu. Hãy đợi khôi phục xong rồi thử lại."
        case .restorePending: return "Hãy đóng hẳn và mở lại ứng dụng để khôi phục dữ liệu rồi chạy lại tác vụ."
        }
    }
}

@MainActor
private enum MoMoSenders {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "CashManagement.MoMo",
        kSecAttrAccount as String: "confirmedSenders"
    ]

    nonisolated static func hash(_ phone: String) -> Data { Data(SHA256.hash(data: Data(phone.utf8))) }

    static func read() throws -> Set<Data> {
        guard !BackupEnvironment.demo else { return [] }
        var search = query
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data,
              let hashes = try? JSONDecoder().decode(Set<Data>.self, from: data) else { throw NoticeError.sender }
        return hashes
    }

    static func set(_ phone: String, confirmed: Bool) throws {
        guard !BackupEnvironment.demo else { return }
        var hashes = try read()
        let digest = hash(phone)
        guard hashes.contains(digest) != confirmed else { return }
        if confirmed { hashes.insert(digest) } else { hashes.remove(digest) }
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(hashes),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NoticeError.sender }
    }
}

struct ScreenNotice: Identifiable, Equatable {
    enum State { case add, possible, existing, bank, unreadable }

    var selectable: Bool { state == .add || state == .possible }
    var held = false

    let id: String
    let notice: ScreenReading.Notice
    var state: State = .unreadable
    var memo: String?
    var amount: Int64?
    var direction: Direction?
}

@MainActor
enum NoticeStore {
    private static var cached: ModelContainer?

    static func senderLookup() -> (String) -> Bool {
        let hashes = (try? MoMoSenders.read()) ?? []
        return { !hashes.isEmpty && hashes.contains(MoMoSenders.hash($0)) }
    }

    static func container() throws -> ModelContainer {
        if let cached {
            if let error = BackupStore.shared.writeError { throw error }
            return cached
        }
        #if DEBUG
        if let screen = DemoScreen.current {
            let container = try screen.makeContainer()
            cached = container
            return container
        }
        #endif
        func openLive(_ directory: URL) throws -> ModelContainer {
            let files = FileManager.default
            var folder = directory
            let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: protection)
            try files.setAttributes(protection, ofItemAtPath: folder.path)
            var localOnly = URLResourceValues()
            localOnly.isExcludedFromBackup = true
            try folder.setResourceValues(localOnly)

            // Set protection on existing files before opening. New SQLite sidecars inherit
            // the directory class. Also set it explicitly on files created during open.
            func protectStoreFiles() throws {
                for file in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                    try files.setAttributes(protection, ofItemAtPath: file.path)
                }
            }
            try protectStoreFiles()
            let container = try openStore(at: folder.appendingPathComponent("notices.store"))
            try protectStoreFiles()
            return container
        }
        do {
            let container = try RestoreFiles.open(openLive)
            cached = container
            // An unreadable inbox must not keep the app closed. It stays for the next launch.
            try? RestoreFiles.replay(in: container.mainContext)
            Task { @MainActor in
                await Task.yield()
                await retryTemplates(in: container.mainContext)
            }
            return container
        } catch {
            throw NoticeError.openStore
        }
    }

    static var schema: Schema {
        Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                StoredCategory.self, EntryPreference.self, StoredCredit.self, DailyTotal.self,
                StoredBudget.self, StoredCategoryRule.self, StoredIgnoredGap.self,
                StoredRecurring.self, StoredSummaryPreference.self, StoredSyncBase.self, StoredSyncState.self,
                StoredCapital.self, StoredAssetChange.self, StoredCoinDay.self])
    }

    static func openStore(at url: URL) throws -> ModelContainer {
        let schema = Self.schema
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = container.mainContext
        context.autosaveEnabled = false
        // Seed arrival times and merge old groups once, including existing manual matches.
        // A recount always sets both, so a missing group finds every older row.
        var legacy = FetchDescriptor<StoredNotice>(predicate: #Predicate<StoredNotice> {
            $0.processed && !$0.isManual && $0.reviewReason == nil && $0.repeatGroup == nil
        })
        legacy.fetchLimit = 1
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        try AfterSave.attempt(in: context) {
            try MissingNoticeStore.migrateIDs(in: context)
            for card in assets where card.syncKey == nil { card.syncKey = UUID().uuidString }
            for card in assets where card.walletRole == nil {
                card.walletRole = !card.isAutomatic && card.name == BankSource.momo.profile.walletName
                    ? BankSource.momo.profile.wallet.rawValue : ""
            }
            try SyncRecords.importLegacyHistory(for: assets, in: context)
            if try context.fetch(legacy).first != nil {
                try PostingSession.stage(.rebuild, in: context)
            }
            if context.hasChanges { try context.save() }
        }
        return container
    }

    // All writes run synchronously on the main actor, including concurrent intent invocations.
    @discardableResult
    static func capture(_ input: BankNotice) throws -> Bool {
        let id = UUID()
        if (try? BackupStore.shared.captureBlocked) == false, let context = try? container().mainContext,
           !context.hasChanges {
            do {
                try insert(input, id: id.uuidString, in: context)
                return true
            } catch NoticeError.rawSave {
                // The failed insert was rolled back. Replay will check the same ID before inserting.
            }
        }
        do { try RestoreFiles.enqueue(input, id: id) } catch { throw NoticeError.rawSave }
        return false
    }

    static func record(_ input: BankNotice, id: String? = nil, in context: ModelContext) throws {
        guard !context.hasChanges else { throw NoticeError.rawSave }
        if let id {
            let deleted = FetchDescriptor<PendingSheetDeletion>(predicate: #Predicate { $0.syncID == id })
            guard try context.fetchCount(deleted) == 0 else { return }
            let query = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.syncID == id })
            if let saved = try context.fetch(query).first {
                try? process(saved, in: context)
                return
            }
        }
        // Only a durable raw notice can leave the restore inbox. Parsing can retry on launch.
        do { try insert(input, id: id ?? UUID().uuidString, in: context) }
        catch NoticeError.resultSave where id != nil { return }
    }

    // Start with a clean context. The first save isolates the raw text from a later parse rollback.
    private static func insert(_ input: BankNotice, id: String, in context: ModelContext) throws {
        let record = StoredNotice(input)
        record.syncID = id
        context.insert(record)
        do {
            try AfterSave.saveOnly(context)
        } catch {
            throw NoticeError.rawSave
        }
        do {
            try process(record, in: context)
        } catch {
            AfterSave.rawNoticeSaved()
            throw error
        }
    }

    private static func retryTemplates(in context: ModelContext) async {
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            !$0.isManual && (!$0.processed || $0.reviewReason != nil)
        })
        guard let rows = try? context.fetch(query) else { return }
        for start in stride(from: 0, to: rows.count, by: 100) {
            await Task.yield()
            let batch = rows[start..<min(start + 100, rows.count)].filter { row in
                guard !row.isDeleted, row.modelContext != nil, !row.isManual,
                      let profile = BankSource(rawValue: row.source)?.profile else { return false }
                let missing = row.missingTemplate || (row.templateVersion == nil && row.reviewReason == profile.noTemplateMessage)
                return !row.processed || profile.shouldRetry(version: row.templateVersion, missingTemplate: missing)
            }
            guard !batch.isEmpty else { continue }
            do { try parse(batch, in: context) }
            catch {
                for row in batch where !row.isDeleted && row.modelContext != nil {
                    try? parse([row], in: context)
                }
            }
        }
    }

    static func process(_ record: StoredNotice, in context: ModelContext) throws {
        guard !record.processed, !record.isManual else { return }
        try parse([record], in: context)
    }

    private static func row(_ record: StoredNotice, input: BankNotice, transaction: CashCore.Transaction) -> Money.Row {
        var value = Money.Row(id: record.persistentModelID, date: record.receivedAt,
                              amount: transaction.amount, direction: transaction.direction)
        value.syncID = record.syncID
        value.notice = input
        value.arrivedAt = record.arrivedAt
        value.balance = transaction.balance
        value.account = transaction.accountLast4
        return value
    }

    static func preview(_ notices: [ScreenReading.Notice], in context: ModelContext) throws -> [ScreenNotice] {
        // IDs survive confirmation, but a relative timestamp cannot identify an event across scans.
        try review(notices.map { ScreenNotice(id: $0.newID(), notice: $0) }, in: context)
    }

    static func refresh(_ page: [ScreenNotice], selected: Set<String>, in context: ModelContext) throws
        -> (page: [ScreenNotice], selected: Set<String>) {
        var kept = selected
        var fresh = try review(page, selected: kept, in: context)
        // Dropping a changed payment can hand its bank match to another selected payment.
        while true {
            let before = kept
            for (old, new) in zip(page, fresh) where old != new { kept.remove(old.id) }
            if kept == before { return (fresh, kept) }
            fresh = try review(page, selected: kept, in: context)
        }
    }

    static func review(_ page: [ScreenNotice], selected: Set<String>? = nil, in context: ModelContext) throws -> [ScreenNotice] {
        try ScreenCapture.requireAvailable()
        var session = try PostingSession(in: context)
        var items = page.map { ScreenNotice(id: $0.id, notice: $0.notice) }
        var candidates = [(Int, Money.Row)]()
        for index in items.indices {
            guard let input = items[index].notice.input, input.receivedAt <= Date(),
                  case .parsed(let transaction) = BankParser.parse(input) else { continue }
            let record = StoredNotice(input)
            record.syncID = items[index].id
            candidates.append((index, row(record, input: input, transaction: transaction)))
            items[index].memo = transaction.description
            items[index].amount = transaction.amount
            items[index].direction = transaction.direction
        }
        let original = session.result
        let rows = candidates.map { $0.1 }
        let slack = Dictionary(uniqueKeysWithValues: candidates.map { ($0.1.id, items[$0.0].notice.slack) })
        let (existing, possible) = session.result.moMoMatches(in: rows, slack: slack)
        try session.propose(.notices(rows.filter { !existing.contains($0.id) }))
        for (index, candidate) in candidates {
            if existing.contains(candidate.id) {
                items[index].state = .existing
            } else if let posted = session.result.rows[candidate.id] {
                items[index].held = posted.possibleDuplicate && !posted.matchesEntry
                if posted.matchesEntry { items[index].state = .existing }
                else if possible.contains(candidate.id) { items[index].state = .possible }
                else { items[index].state = posted.possibleDuplicate ? .bank : .add }
            } else {
                throw NoticeError.pageChanged
            }
        }
        // Keep identity and overlap decisions for the whole scan. Only saved rows compete for bank coverage.
        if let selected {
            let saving = candidates.filter { index, _ in
                items[index].state == .bank || (items[index].selectable && selected.contains(items[index].id))
            }
            var subset = original
            try subset.apply(.notices(saving.map { $0.1 }), now: Date())
            for (index, candidate) in candidates {
                let posted = subset.rows[candidate.id]
                items[index].held = posted?.possibleDuplicate == true && posted?.matchesEntry == false
            }
        }
        return items
    }

    static func record(_ page: [ScreenNotice], selected: Set<String>, in context: ModelContext) throws {
        guard !context.hasChanges, try review(page, selected: selected, in: context) == page else { throw NoticeError.pageChanged }
        let saving = page.filter { $0.state == .bank || ($0.selectable && selected.contains($0.id)) }
        guard !saving.isEmpty else { return }
        var expected = [String: Bool]()
        let records = try saving.map { item -> StoredNotice in
            guard let input = item.notice.input else { throw NoticeError.pageChanged }
            let record = StoredNotice(input)
            record.syncID = item.id
            expected[item.id] = item.held
            return record
        }
        // Detached records enter SwiftData only when the whole posting has been checked.
        try parse(records, expected: expected, in: context)
    }

    private static func parse(_ records: [StoredNotice], expected: [String: Bool]? = nil,
                              in context: ModelContext) throws {
        try AfterSave.begin(in: context, including: records.first)
        try AfterSave.attempt(in: context, failure: expected == nil ? NoticeError.resultSave : nil) {
            if try context.fetchCount(FetchDescriptor<StoredAsset>()) == 0 {
                for card in AssetStore.initialCards() { context.insert(card) }
            }
            var parsed: [(StoredNotice, Money.Row)] = []
            for record in records {
                guard let input = record.input else { throw NoticeError.resultSave }
                let profile = input.source.profile
                switch BankParser.parse(input) {
                case .needsReview(let reason):
                    guard expected == nil else { throw NoticeError.pageChanged }
                    record.processed = true
                    record.missingTemplate = reason == .noTemplate
                    switch reason {
                    case .noTemplate: record.reviewReason = profile.noTemplateMessage
                    case .invalidTitle: record.reviewReason = "Tiêu đề không khớp mẫu số tiền có dấu của \(profile.name)."
                    }
                case .parsed(let transaction):
                    let value = row(record, input: input, transaction: transaction)
                    parsed.append((record, value))
                    record.memo = transaction.description
                    record.missingTemplate = false
                }
                record.templateVersion = profile.templateVersion
            }
            if !parsed.isEmpty {
                var session = try PostingSession(in: context)
                let before = session.result
                let notices = parsed.map { $0.0 }
                try session.propose(.notices(parsed.map { $0.1 }), including: notices)
                if let expected {
                    guard session.result.preservesLedger(before) else { throw NoticeError.manualOverlap }
                    for (_, row) in parsed {
                        guard let key = row.syncID, let posted = session.result.rows[row.id] else {
                            throw NoticeError.pageChanged
                        }
                        // Omitting a matched item can free its manual entry to cover a second payment.
                        if posted.matchesEntry { throw NoticeError.manualOverlap }
                        guard expected[key] == posted.possibleDuplicate else { throw NoticeError.pageChanged }
                    }
                }
                session.apply(in: context)
                try CategoryRuleStore.apply(to: notices, in: context)
            }
            try AfterSave.commit(in: context)
        }
    }

    static func moveSuggestions(for id: PersistentIdentifier, in context: ModelContext) throws -> [NoticeSnapshot] {
        try PostingSession(in: context).suggestions(for: id)
    }

    static func markMove(_ id: PersistentIdentifier, otherCard: PersistentIdentifier?,
                         in context: ModelContext) throws {
        let change = otherCard.map { Money.Change.mark(id, other: $0) } ?? .unmark(id)
        try saveMove(change, id: id, in: context)
    }

    static func joinMove(_ id: PersistentIdentifier, with peer: PersistentIdentifier, in context: ModelContext) throws {
        try saveMove(.join(id, peer), id: id, in: context)
    }

    private static func saveMove(_ change: Money.Change, id: PersistentIdentifier, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        var session = try PostingSession(in: context)
        let prior = session.result.momoSender(for: id)
        try session.propose(change)
        let sender = session.result.momoSender(for: id)
        // Fail closed across the two stores. Forget before undo, remember only after a successful save.
        if let prior, prior != sender { try MoMoSenders.set(prior, confirmed: false) }
        session.apply(in: context)
        try AfterSave.commit(in: context)
        if let sender { try? MoMoSenders.set(sender, confirmed: true) }
    }

    static func delete(_ record: StoredNotice, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        try AfterSave.attempt(in: context, failure: NoticeError.deletion) {
            try PostingSession.stage(.delete(record.persistentModelID), in: context)
            if let id = record.syncID { context.insert(PendingSheetDeletion(id)) }
            record.credit?.updatedAt = Date()
            context.delete(record)
            try AfterSave.commit(in: context)
        }
    }
}
