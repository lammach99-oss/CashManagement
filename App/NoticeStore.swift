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
    static let didChange = Notification.Name("CashManagement.NoticesChanged")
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
                StoredRecurring.self, StoredSummaryPreference.self])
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
        guard try context.fetch(legacy).first != nil else { return container }
        let parsed = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.reviewReason == nil
        }))
        for (amount, rows) in Dictionary(grouping: parsed, by: \.amount) {
            guard let amount else { continue }
            for direction in Set(rows.compactMap(\.direction)) {
                EntryStore.recount(amount, direction: direction, in: rows)
            }
        }
        if context.hasChanges { try context.save() }
        return container
    }

    static func save(_ context: ModelContext, staging: Bool = false) throws {
        if !staging, let error = BackupStore.shared.writeError {
            context.rollback()
            throw error
        }
        let changed = context.hasChanges
        try context.save()
        if changed && !staging { BackupStore.changed() }
    }

    // All writes run synchronously on the main actor, including concurrent intent invocations.
    @discardableResult
    static func capture(_ input: BankNotice) throws -> Bool {
        if try BackupStore.shared.captureBlocked {
            do { try RestoreFiles.enqueue(input) } catch { throw NoticeError.rawSave }
            return false
        }
        let context = try container().mainContext
        try record(input, in: context)
        return true
    }

    static func record(_ input: BankNotice, id: String? = nil, in context: ModelContext) throws {
        if let id {
            let deleted = FetchDescriptor<PendingSheetDeletion>(predicate: #Predicate { $0.syncID == id })
            guard try context.fetchCount(deleted) == 0 else { return }
            let query = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.syncID == id })
            if let saved = try context.fetch(query).first {
                try process(saved, in: context)
                return
            }
        }
        let record = StoredNotice(input)
        record.syncID = id ?? UUID().uuidString
        context.insert(record)
        do {
            try save(context)
        } catch {
            context.rollback()
            throw NoticeError.rawSave
        }
        try process(record, in: context)
    }

    static func process(_ record: StoredNotice, in context: ModelContext) throws {
        guard !record.processed, !record.isManual else { return }
        defer { CreditStore.changed(in: context, source: didChange) }
        do {
            guard let input = record.input else { throw NoticeError.resultSave }
            switch BankParser.parse(input) {
            case .needsReview(let reason):
                record.processed = true
                switch reason {
                case .noTemplate: record.reviewReason = "Chưa có mẫu thông báo MoMo."
                case .invalidTitle: record.reviewReason = "Tiêu đề không khớp mẫu số tiền có dấu của Techcombank."
                }
            case .parsed(let transaction):
                let rows = try EntryStore.peers(transaction.amount, in: context)
                record.direction = transaction.direction.rawValue
                record.amount = transaction.amount
                record.balance = transaction.balance
                record.accountLast4 = transaction.accountLast4
                record.memo = transaction.description
                record.processed = true
                EntryStore.recount(transaction.amount, direction: transaction.direction.rawValue, in: rows + [record])
                try CategoryRuleStore.apply(to: record, in: context)
            }
            try save(context)
        } catch {
            context.rollback() // Only undoes changes made since the raw save.
            throw NoticeError.resultSave
        }
    }

    static func delete(_ record: StoredNotice, in context: ModelContext) throws {
        do {
            if let amount = record.amount, let direction = record.direction {
                let rows = try EntryStore.peers(amount, in: context)
                EntryStore.recount(amount, direction: direction, in: rows, deleting: record)
            }
            if let id = record.syncID { context.insert(PendingSheetDeletion(id)) }
            record.credit?.updatedAt = Date()
            context.delete(record)
            try save(context)
            CreditStore.changed(in: context, source: didChange)
        } catch {
            context.rollback()
            throw NoticeError.deletion
        }
    }
}
