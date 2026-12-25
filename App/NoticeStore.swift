import CashCore
import Foundation
import SwiftData

enum NoticeError: LocalizedError {
    case openStore, rawSave, resultSave, deletion, restorePending, restoring

    var errorDescription: String? {
        switch self {
        case .openStore: return "Không mở được kho dữ liệu trên iPhone. Hãy mở khóa máy rồi thử lại."
        case .rawSave: return "Không lưu được thông báo gốc. Hãy kiểm tra dung lượng rồi chạy lại tác vụ."
        case .resultSave: return "Đã lưu thông báo gốc. Hãy mở chi tiết trong ứng dụng và chọn Phân tích lại."
        case .deletion: return "Không xóa được thông báo. Hãy thử lại."
        case .restoring: return "Đang khôi phục dữ liệu. Hãy đợi khôi phục xong rồi thử lại."
        case .restorePending: return "Hãy đóng hẳn và mở lại ứng dụng để khôi phục dữ liệu rồi chạy lại tác vụ."
        }
    }
}

@MainActor
enum NoticeStore {
    private static var cached: ModelContainer?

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
                StoredRecurring.self, StoredSummaryPreference.self, StoredSyncBase.self, StoredSyncState.self])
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
                try process(saved, in: context)
                return
            }
        }
        try insert(input, id: id ?? UUID().uuidString, in: context)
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
        for row in rows {
            await Task.yield()
            guard !row.isDeleted, row.modelContext != nil, !row.isManual,
                  let profile = BankSource(rawValue: row.source)?.profile else { continue }
            if !row.processed {
                try? process(row, in: context)
                continue
            }
            let missing = row.missingTemplate || (row.templateVersion == nil && row.reviewReason == profile.noTemplateMessage)
            if profile.shouldRetry(version: row.templateVersion, missingTemplate: missing) {
                try? parse(row, in: context)
            }
        }
    }

    static func process(_ record: StoredNotice, in context: ModelContext) throws {
        guard !record.processed, !record.isManual else { return }
        try parse(record, in: context)
    }

    private static func parse(_ record: StoredNotice, in context: ModelContext) throws {
        try AfterSave.begin(in: context, including: record)
        try AfterSave.attempt(in: context, failure: NoticeError.resultSave) {
            guard let input = record.input else { throw NoticeError.resultSave }
            let profile = input.source.profile
            switch BankParser.parse(input) {
            case .needsReview(let reason):
                record.processed = true
                record.missingTemplate = reason == .noTemplate
                switch reason {
                case .noTemplate: record.reviewReason = profile.noTemplateMessage
                case .invalidTitle: record.reviewReason = "Tiêu đề không khớp mẫu số tiền có dấu của \(profile.name)."
                }
            case .parsed(let transaction):
                if !profile.carriesBalance { _ = try AssetStore.load(in: context) }
                var value = Money.Row(id: record.persistentModelID, date: record.receivedAt,
                                      amount: transaction.amount, direction: transaction.direction)
                value.syncID = record.syncID
                value.notice = input
                value.arrivedAt = record.arrivedAt
                value.balance = transaction.balance
                value.account = transaction.accountLast4
                try PostingSession.stage(.notice(value), in: context, including: record)
                record.memo = transaction.description
                record.missingTemplate = false
                try CategoryRuleStore.apply(to: record, in: context)
            }
            record.templateVersion = profile.templateVersion
            try AfterSave.commit(in: context)
        }
    }

    static func moveSuggestions(for id: PersistentIdentifier, in context: ModelContext) throws -> [NoticeSnapshot] {
        try PostingSession(in: context).suggestions(for: id)
    }

    static func markMove(_ id: PersistentIdentifier, otherCard: PersistentIdentifier?,
                         in context: ModelContext) throws {
        let change = otherCard.map { Money.Change.mark(id, other: $0) } ?? .unmark(id)
        try AfterSave.begin(in: context)
        try PostingSession.stage(change, in: context)
        try AfterSave.commit(in: context)
    }

    static func joinMove(_ id: PersistentIdentifier, with peer: PersistentIdentifier, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        try PostingSession.stage(.join(id, peer), in: context)
        try AfterSave.commit(in: context)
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
