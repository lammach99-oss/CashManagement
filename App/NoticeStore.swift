import CashCore
import Foundation
import SwiftData

enum NoticeError: LocalizedError {
    case openStore, rawSave, resultSave, deletion, restorePending

    var errorDescription: String? {
        switch self {
        case .openStore: return "Không mở được kho dữ liệu trên iPhone. Hãy mở khóa máy rồi thử lại."
        case .rawSave: return "Không lưu được thông báo gốc. Hãy kiểm tra dung lượng rồi chạy lại tác vụ."
        case .resultSave: return "Đã lưu thông báo gốc. Hãy mở chi tiết trong ứng dụng và chọn Phân tích lại."
        case .deletion: return "Không xóa được thông báo. Hãy thử lại."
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
            guard !BackupStore.shared.restorePending else { throw NoticeError.openStore }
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
            return container
        } catch {
            throw NoticeError.openStore
        }
    }

    static var schema: Schema {
        Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                StoredCategory.self, EntryPreference.self])
    }

    static func openStore(at url: URL) throws -> ModelContainer {
        let schema = Self.schema
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        container.mainContext.autosaveEnabled = false
        return container
    }

    static func save(_ context: ModelContext) throws {
        guard !BackupStore.shared.restorePending else {
            context.rollback()
            throw NoticeError.openStore
        }
        let changed = context.hasChanges
        try context.save()
        if changed { BackupStore.changed() }
    }

    // All writes run synchronously on the main actor, including concurrent intent invocations.
    static func capture(_ input: BankNotice) throws {
        let context = try container().mainContext
        let record = StoredNotice(input)
        record.syncID = UUID().uuidString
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
        defer { NotificationCenter.default.post(name: didChange, object: nil) }
        do {
            guard let input = record.input else { throw NoticeError.resultSave }
            switch BankParser.parse(input) {
            case .needsReview(let reason):
                switch reason {
                case .noTemplate: record.reviewReason = "Chưa có mẫu thông báo MoMo."
                case .invalidTitle: record.reviewReason = "Tiêu đề không khớp mẫu số tiền có dấu của Techcombank."
                }
            case .parsed(let transaction):
                if transaction.balance != nil {
                    let start = input.receivedAt.addingTimeInterval(-DuplicateRule.window)
                    let end = input.receivedAt.addingTimeInterval(DuplicateRule.window)
                    let nearby = FetchDescriptor<StoredNotice>(predicate: #Predicate {
                        $0.receivedAt >= start && $0.receivedAt <= end
                    })
                    record.possibleDuplicate = try context.fetch(nearby).contains { other in
                        // An unprocessed original counts nowhere yet, so its repeat must not be excluded too.
                        guard other.processed, !other.isManual, other.persistentModelID != record.persistentModelID,
                              let previous = other.input else { return false }
                        return DuplicateRule.matches(input, previous: previous, parsedBalance: transaction.balance)
                    }
                }
                // A real bank balance still corrects the wallet when only the cash flow is in doubt.
                if !record.possibleDuplicate {
                    try EntryStore.match(record, amount: transaction.amount, direction: transaction.direction, in: context)
                }
                record.direction = transaction.direction.rawValue
                record.amount = transaction.amount
                record.balance = transaction.balance
                record.accountLast4 = transaction.accountLast4
                record.memo = transaction.description
            }
            record.processed = true
            if record.balance != nil, !record.possibleDuplicate || record.matchedEntryID != nil {
                let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.isAutomatic && $0.shortfall > 0 })
                if let card = try context.fetch(query).first, let bank = try AssetStore.bankBalance(in: context),
                   bank.date >= (card.updatedAt ?? .distantPast) {
                    card.shortfall = 0
                }
            }
            try save(context)
        } catch {
            context.rollback() // Only undoes changes made since the raw save.
            throw NoticeError.resultSave
        }
    }

    static func delete(_ record: StoredNotice, in context: ModelContext) throws {
        func candidate(_ notice: StoredNotice) -> DuplicateRule.Candidate<PersistentIdentifier>? {
            guard !notice.isManual, let input = notice.input else { return nil }
            return .init(id: notice.persistentModelID, notice: input, balance: notice.balance,
                         isFlagged: notice.possibleDuplicate && notice.matchedEntryID == nil)
        }

        do {
            if let deleted = candidate(record), !deleted.isFlagged, deleted.balance != nil {
                let start = deleted.notice.receivedAt.addingTimeInterval(-DuplicateRule.window)
                let end = deleted.notice.receivedAt.addingTimeInterval(DuplicateRule.window)
                let nearby = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
                    $0.receivedAt >= start && $0.receivedAt <= end
                }))
                if let id = DuplicateRule.promoted(afterDeleting: deleted, among: nearby.compactMap(candidate)) {
                    let survivor = nearby.first { $0.persistentModelID == id }
                    survivor?.matchedEntryID = record.matchedEntryID
                    survivor?.possibleDuplicate = record.matchedEntryID != nil
                    // Same transaction: keep its first time, or an old balance would look like the newest one.
                    survivor?.receivedAt = min(deleted.notice.receivedAt, survivor?.receivedAt ?? .distantFuture)
                }
            }
            try EntryStore.undo(record, in: context)
            if record.isManual {
                try EntryStore.releaseNotice(for: record, in: context)
            }
            if let id = record.syncID { context.insert(PendingSheetDeletion(id)) }
            context.delete(record)
            try save(context)
            NotificationCenter.default.post(name: didChange, object: nil)
        } catch {
            context.rollback()
            throw NoticeError.deletion
        }
    }
}
