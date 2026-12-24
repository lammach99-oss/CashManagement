#if DEBUG
import CashCore
import Foundation
import SwiftData

@MainActor
enum EntryDemo {
    static func populate(_ screen: DemoScreen, in context: ModelContext) throws {
        var draft = try EntryStore.newDraft(in: context)
        if case .asset(let cash) = draft.card {
            try AssetStore.setAmount(12_000_000, id: cash, in: context)
        }
        if screen == .quickReview {
            let notices = try context.fetch(FetchDescriptor<StoredNotice>())
            if let momo = notices.first(where: { $0.source == "momo" }) {
                momo.receivedAt = Date()
                try context.save()
            }
        }
        guard screen == .detailManual || screen == .reportCategory || screen == .entrySaved else { return }
        let samples: [(String, Int64, String)] = [
            ("an-uong", 85_000, "Bữa trưa"), ("nha-o", 4_500_000, "Tiền nhà"),
            ("an-uong", 1_250_000, "Đi chợ"), ("di-lai", 720_000, "Đi lại"),
            ("hoa-don", 450_000, "Tiền điện")
        ]
        for (category, amount, memo) in samples {
            draft.amount = amount
            draft.content = memo
            draft.categoryID = category
            try EntryStore.save(draft, editing: nil, accepting: [], in: context)
            if screen == .detailManual || screen == .entrySaved { break }
        }
    }

    static func checkMigration(in context: ModelContext, backupFixture: URL? = nil) throws {
        guard let card = try EntryStore.cards(in: context).first(where: { !$0.isAutomatic })
        else { fatalError("Missing manual card") }
        let category = try EntryStore.addCategory(name: "Thử", direction: .incoming, in: context)
        var draft = EntryDraft(direction: .incoming, amount: 100, categoryID: category.id, card: .asset(card.id))
        let id = try EntryStore.save(draft, editing: nil, accepting: [], in: context)
        guard let row = try NoticeSnapshotQueries.fetchRecord(id: id, in: context),
              row.card?.amount == card.amount + 100, row.categoryID == category.id, row.isManual else {
            fatalError("Entry failed after migration")
        }
        try EntryStore.deleteCategory(id: category.id, in: context)
        guard row.categoryID == nil, row.categoryName == nil else { fatalError("Deleted category still in use") }
        draft.categoryID = nil
        try AssetStore.setAmount(500, id: card.id, in: context)
        for amount in [Int64(200), 300] {
            draft.amount = amount
            try EntryStore.save(draft, editing: id, accepting: [], in: context)
            guard row.card?.amount == 500, row.categoryID == nil else { fatalError("Lost typed balance") }
        }
        try NoticeStore.delete(row, in: context)
        guard try EntryStore.cards(in: context).first(where: { $0.id == card.id })?.amount == 500
        else { fatalError("Deletion changed corrected balance") }
        guard try EntryStore.newDraft(in: context).card == .asset(card.id) else { fatalError("Last card lost") }
        try checkReversals(card: card, in: context)
        try checkWindows(in: context)
        try checkCompletion(card: card, in: context)
        try checkGoldLink(in: context)
        if let backupFixture { try checkBackup(backupFixture, in: context) }
    }

    private static func checkBackup(_ fixture: URL, in context: ModelContext) throws {
        let folder = try BackupArchive.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let restored = folder.appendingPathComponent("restored.store")
        // Keep the synchronous migration check deterministic. Only the DEBUG
        // fixture waits for the background worker, which never uses SwiftData.
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            do {
                let password = UUID().uuidString
                let key = try BackupKey.derive(password)
                let data = try BackupArchive.seal(store: fixture, key: key)
                let raw = try BackupArchive.open(data, password: password)
                try raw.write(to: restored, options: .completeFileProtection)
                try BackupArchive.check(restored)
                do {
                    _ = try BackupArchive.open(data, password: UUID().uuidString)
                    fatalError("Accepted wrong password")
                } catch BackupError.password {}
                var changed = data
                changed[changed.count - 1] ^= 1
                do {
                    _ = try BackupArchive.open(changed, password: password)
                    fatalError("Accepted damaged backup")
                } catch BackupError.password {}
            } catch { fatalError("Backup round trip failed") }
        }
        group.wait()
        try autoreleasepool {
            let copy = try NoticeStore.openStore(at: restored)
            let other = copy.mainContext
            let notices = FetchDescriptor<StoredNotice>(sortBy: [SortDescriptor(\.receivedAt)])
            let assets = FetchDescriptor<StoredAsset>(sortBy: [SortDescriptor(\.sortOrder)])
            let deleted = FetchDescriptor<PendingSheetDeletion>()
            let original = try context.fetch(notices)
            let recovered = try other.fetch(notices)
            // SwiftData object identifiers can be local to their container.
            guard !original.isEmpty, original.count == recovered.count,
                  zip(original, recovered).allSatisfy({ a, b in
                      a.syncID == b.syncID && a.receivedAt == b.receivedAt && a.title == b.title &&
                      a.body == b.body && a.memo == b.memo && a.amount == b.amount && a.balance == b.balance
                  }),
                  try context.fetch(assets).map(\.name) == other.fetch(assets).map(\.name),
                  try context.fetch(assets).map(\.amount) == other.fetch(assets).map(\.amount),
                  try context.fetch(deleted).map(\.syncID).sorted() == other.fetch(deleted).map(\.syncID).sorted()
            else { fatalError("Backup changed records") }
        }
    }

    private static func checkGoldLink(in context: ModelContext) throws {
        let cards = try AssetStore.load(in: context)
        guard let gold = cards.first(where: { $0.name == "Vàng" }),
              let bank = cards.first(where: { $0.isAutomatic }) else { return }
        try AssetStore.rename("Sổ vàng", id: gold.id, in: context)
        try AssetStore.rename("Vàng", id: bank.id, in: context)
        let draft = GoldTradeDraft(isBuy: true, kind: .ring, chi: 1, pricePerChi: 100, date: Date(), note: "")
        try GoldTradeStore.save(draft, editing: nil, in: context)
        guard let linked = try AssetStore.load(in: context).first(where: { $0.usesGoldTrades }),
              !linked.isAutomatic, linked.name == "Sổ vàng 2", linked.goldPositions.first?.kind == .ring,
              let trade = try GoldTradeStore.trades(in: context).first else { fatalError("Wrong gold card") }
        try GoldTradeStore.delete(id: trade.id, in: context)
        try AssetStore.delete(id: linked.id, in: context)
        try AssetStore.rename(bank.name, id: bank.id, in: context)
        try AssetStore.rename(gold.name, id: gold.id, in: context)
    }

    private static func save(_ draft: EntryDraft, in context: ModelContext) throws -> StoredNotice {
        let id = try EntryStore.save(draft, editing: nil, accepting: [], in: context)
        guard let row = try NoticeSnapshotQueries.fetchRecord(id: id, in: context), row.syncID != nil
        else { fatalError("Missing manual entry or sync ID") }
        return row
    }

    private static func checkReversals(card: AssetSnapshot, in context: ModelContext) throws {
        try AssetStore.setAmount(0, id: card.id, in: context)
        let income = EntryDraft(direction: .incoming, amount: 100_000, card: .asset(card.id))
        let expense = EntryDraft(amount: 80_000, card: .asset(card.id))
        for incomeFirst in [true, false] {
            let credit = try save(income, in: context)
            let debit = try save(expense, in: context)
            guard let asset = credit.card, asset.amount == 20_000, asset.shortfall == 0
            else { fatalError("Wrong balance after spending income") }
            try NoticeStore.delete(incomeFirst ? credit : debit, in: context)
            guard asset.amount == (incomeFirst ? 0 : 100_000), asset.shortfall == (incomeFirst ? 80_000 : 0)
            else { fatalError("Lost reversal shortfall") }
            try NoticeStore.delete(incomeFirst ? debit : credit, in: context)
            guard asset.amount == 0, asset.shortfall == 0 else { fatalError("Reversal created money") }
        }
        let other = try AssetStore.add(name: "Ví khác", in: context)
        let credit = try save(income, in: context)
        let payment = try save(expense, in: context)
        var moved = income
        moved.card = .asset(other)
        let warnings = try EntryStore.warnings(for: moved, editing: credit.persistentModelID, in: context)
        try EntryStore.save(moved, editing: credit.persistentModelID, accepting: warnings, in: context)
        guard let source = payment.card, source.shortfall == 80_000, source.amount == 0,
              credit.card?.amount == 100_000 else { fatalError("Moving income lost the shortfall") }
        try NoticeStore.delete(payment, in: context)
        guard source.amount == 0, source.shortfall == 0 else { fatalError("Moving income created money") }
        try NoticeStore.delete(credit, in: context)
        try AssetStore.delete(id: other, in: context)
        do {
            _ = try save(EntryDraft(amount: Portfolio.maximumAmount + 1), in: context)
            fatalError("Oversize entry accepted")
        } catch EntryError.amount {}
        try AssetStore.setAmount(100_000, id: card.id, in: context)
        let debit = try save(expense, in: context)
        try AssetStore.setHoldings([.gold(chi: 1)], id: card.id, in: context)
        try AssetStore.setHoldings([], id: card.id, in: context)
        guard let asset = debit.card else { fatalError("Lost card") }
        let frozen = asset.amount
        try NoticeStore.delete(debit, in: context)
        guard asset.amount == frozen else { fatalError("Old expense changed frozen balance") }
    }

    private static func capture(_ bank: BankSource, title: String, body: String = "Gốc",
                                at date: Date = Date(), in context: ModelContext) throws -> StoredNotice {
        let notice = StoredNotice(BankNotice(source: bank, title: title, subtitle: "", body: body, receivedAt: date))
        context.insert(notice)
        try context.save()
        try NoticeStore.process(notice, in: context)
        return notice
    }

    private static func checkWindows(in context: ModelContext) throws {
        let start = Date().addingTimeInterval(-100_000)
        let a = try save(EntryDraft(amount: 456, date: start), in: context)
        let b = try save(EntryDraft(amount: 456, date: start.addingTimeInterval(1_800)), in: context)
        let first = try capture(.techcombank, title: "- VND 456", at: start.addingTimeInterval(3_600), in: context)
        guard first.matchedEntryID == b.syncID else { fatalError("Did not choose closest free entry") }
        let second = try capture(.techcombank, title: "- VND 456", at: start.addingTimeInterval(87_300), in: context)
        guard first.matchedEntryID == a.syncID, second.matchedEntryID == b.syncID,
              first.possibleDuplicate, second.possibleDuplicate else { fatalError("Overlapping windows lost a match") }
        var changed = try EntryStore.draft(for: b.persistentModelID, in: context)
        changed.amount = 457
        try EntryStore.save(changed, editing: b.persistentModelID, accepting: [], in: context)
        guard NoticeSnapshot(second).isCounted, second.matchedEntryID == nil, first.possibleDuplicate
        else { fatalError("Edit released the wrong notice") }
        changed.amount = 456
        let warnings = try EntryStore.warnings(for: changed, editing: b.persistentModelID, in: context)
        try EntryStore.save(changed, editing: b.persistentModelID, accepting: warnings, in: context)
        try NoticeStore.delete(a, in: context)
        guard first.matchedEntryID == b.syncID, first.possibleDuplicate, NoticeSnapshot(second).isCounted
        else { fatalError("Released notice did not use the free entry") }
        for row in [b, first, second] { try NoticeStore.delete(row, in: context) }
    }

    private static func checkCompletion(card: AssetSnapshot, in context: ModelContext) throws {
        let momo = try capture(.momo, title: "Thanh toán", in: context)
        var draft = try EntryStore.draft(for: momo.persistentModelID, in: context)
        draft.card = .none
        draft.amount = 123
        draft.categoryID = "di-lai"
        try EntryStore.save(draft, editing: momo.persistentModelID, accepting: [], in: context)
        try NoticeStore.process(momo, in: context)
        let bank = try capture(.techcombank, title: "- VND 123", in: context)
        guard momo.body == "Gốc", momo.source == "momo", NoticeSnapshot(momo).isCounted,
              momo.syncID != nil, bank.matchedEntryID == momo.syncID, bank.possibleDuplicate, !NoticeSnapshot(bank).isCounted,
              try EntryStore.warnings(for: draft, editing: nil, in: context) == [.possibleDuplicate(NoticeSnapshot(bank))]
        else { fatalError("Completion or duplicate check failed") }
        draft.card = .asset(card.id)
        try AssetStore.setAmount(500, id: card.id, in: context)
        let accepted = try EntryStore.warnings(for: draft, editing: nil, in: context)
        try AssetStore.setAmount(100, id: card.id, in: context)
        do {
            try EntryStore.save(draft, editing: nil, accepting: accepted, in: context)
            fatalError("A prior duplicate warning accepted a new overdraft")
        } catch EntryError.confirm {}
        guard !context.hasChanges else { fatalError("Rejected entry left pending writes") }
        try AssetStore.setAmount(card.amount, id: card.id, in: context)
        let second = try capture(.techcombank, title: "- VND 123", in: context)
        guard NoticeSnapshot(second).isCounted else { fatalError("One entry hid two payments") }
        try NoticeStore.delete(second, in: context)
        try EntryStore.countDuplicate(id: bank.persistentModelID, in: context)
        guard bank.matchedEntryID == nil, NoticeSnapshot(bank).isCounted else { fatalError("Duplicate override failed") }
        try NoticeStore.delete(bank, in: context)
        let original = try capture(.techcombank, title: "- VND 123", body: "Số dư: VND 900", in: context)
        let last = try capture(.techcombank, title: "- VND 123", body: "Số dư: VND 900", in: context)
        guard original.matchedEntryID == momo.syncID, last.matchedEntryID == nil, last.possibleDuplicate
        else { fatalError("Bank repeat claimed a second entry") }
        try NoticeStore.delete(original, in: context)
        guard last.matchedEntryID == momo.syncID, !NoticeSnapshot(last).isCounted
        else { fatalError("Repeat did not inherit the match") }
        try NoticeStore.delete(momo, in: context)
        guard NoticeSnapshot(last).isCounted else { fatalError("Payment lost with its manual entry") }
        try NoticeStore.delete(last, in: context)
    }
}
#endif
