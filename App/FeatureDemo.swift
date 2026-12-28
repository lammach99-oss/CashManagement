#if DEBUG
import CashCore
import Foundation
import SwiftData

@MainActor
enum FeatureDemo {
    private static func checkMigration() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notices.store")
        // Keep the old roster independent of NoticeStore.schema. DemoData holds the frozen 1.4 fields.
        try autoreleasepool {
            let schema = Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                                 StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                                 StoredCategory.self, EntryPreference.self, StoredCredit.self, DailyTotal.self])
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(container)
            let card = StoredCredit(kind: .card, name: "Thẻ Mây", colorIndex: 0, now: Date())
            let row = StoredNotice(manualAt: Date().addingTimeInterval(-90 * 86_400))
            row.amount = 400
            row.direction = Direction.outgoing.rawValue
            context.insert(card)
            context.insert(row)
            row.credit = card
            try context.save()
        }
        try autoreleasepool {
            let container = try NoticeStore.openStore(at: url)
            let context = container.mainContext
            guard let old = try NoticeSnapshotQueries.fetchAll(in: context).first,
                  old.creditName == "Thẻ Mây", old.amount == 400, old.isCounted,
                  try MonthlySummary.isEnabled(in: context) else { fatalError("Lost 1.4 purchase or defaults") }
            try checkBudget(in: context)
        }
        try autoreleasepool {
            let container = try NoticeStore.openStore(at: url)
            let context = container.mainContext
            guard try BudgetStore.warnings(now: Date(), in: context).isEmpty,
                  try BudgetStore.load(month: Date(), in: context).count == 1
            else { fatalError("Budget warning repeated after reopening") }
            try BudgetStore.remove(categoryID: nil, in: context)
            try checkCategories(in: context)
            try checkRecurring(in: context)
            try checkGaps(in: context)
        }
    }

    private static func checkBudget(in context: ModelContext) throws {
        try BudgetStore.set(limit: 100, categoryID: nil, in: context)
        try NoticeStore.record(BankNotice(source: .techcombank, title: "- VND 85", subtitle: "",
                                         body: "Quán trúc", receivedAt: Date()), in: context)
        let warnings = try BudgetStore.warnings(now: Date(), in: context)
        guard warnings.count == 1, let near = warnings.first, near.state.level == .near
        else { fatalError("Background notice missed a budget") }
        try BudgetStore.markSent(near, in: context)
        guard try BudgetStore.warnings(now: Date(), in: context).isEmpty
        else { fatalError("Near warning repeated") }
        try BudgetStore.set(limit: 70, categoryID: nil, in: context)
        let changed = try BudgetStore.warnings(now: Date(), in: context)
        guard changed.count == 1, let over = changed.first, over.state.level == .over
        else { fatalError("Expected only an over warning") }
        try BudgetStore.markSent(over, in: context)
        try BudgetStore.set(limit: 100, categoryID: nil, in: context)
    }

    private static func checkCategories(in context: ModelContext) throws {
        let target = try EntryStore.addCategory(name: "Quán nhỏ", direction: .outgoing, in: context)
        let blank = try cafe(3, in: context)
        let first = try cafe(1, in: context)
        let second = try cafe(0, in: context)
        try EntryStore.setCategory(target.id, id: second, in: context)
        guard let offer = try CategoryRuleStore.suggestion(for: second, in: context), offer.earlierCount == 2
        else { fatalError("Missing earlier purchase") }
        try EntryStore.setCategory("di-lai", id: first, in: context)
        try CategoryRuleStore.accept(offer, fillEarlier: true, in: context)
        let third = try cafe(2, in: context)
        guard try EntryStore.record(blank, in: context).categoryID == target.id,
              try EntryStore.record(first, in: context).categoryID == "di-lai",
              try EntryStore.record(third, in: context).categoryID == target.id
        else { fatalError("Rule overwrote a choice or missed a parsed notice") }
        try BudgetStore.set(limit: 50_000, categoryID: target.id, in: context)
        try EntryStore.deleteCategory(id: target.id, in: context)
        guard try CategoryRuleStore.load(in: context).isEmpty,
              try BudgetStore.load(month: Date(), in: context).isEmpty,
              try EntryStore.record(third, in: context).categoryID == nil
        else { fatalError("Deleted category still in use") }

        // A stale rule fails after posting, but the saved raw notice must still appear.
        let stale = CategoryRule(id: UUID().uuidString, words: offer.words, source: BankSource.techcombank.rawValue,
                                 direction: .outgoing, categoryID: target.id)
        context.insert(StoredCategoryRule(stale))
        try AfterSave.saveOnly(context)
        let before = AfterSave.revision
        do {
            // Without an ID, as from the shortcut, the caller hears about the failure.
            try NoticeStore.record(cafeNotice(4), in: context)
            fatalError("Accepted a missing category")
        } catch NoticeError.resultSave {}
        let raw = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate { !$0.processed }))
        guard !context.hasChanges, AfterSave.revision == before + 1, raw.count == 1, let notice = raw.first,
              notice.amount == nil else { fatalError("Lost or partially processed the raw notice") }
        try CategoryRuleStore.delete(id: stale.id, in: context)
        try NoticeStore.process(notice, in: context)
        guard notice.processed, notice.amount == 36_000 else { fatalError("Raw notice retry failed") }
    }

    private static func cafeNotice(_ hoursAgo: Int) -> BankNotice {
        BankNotice(source: .techcombank, title: "- VND \(32_000 + hoursAgo * 1_000)", subtitle: "",
                   body: "Thanh toán Quán Tre \(hoursAgo)",
                   receivedAt: Date().addingTimeInterval(-3600 * Double(hoursAgo)))
    }

    private static func cafe(_ hoursAgo: Int, in context: ModelContext) throws -> PersistentIdentifier {
        let id = UUID().uuidString
        try NoticeStore.record(cafeNotice(hoursAgo), id: id, in: context)
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.syncID == id })
        guard let row = try context.fetch(query).first else { throw EntryError.unavailable }
        return row.persistentModelID
    }

    private static func checkRecurring(in context: ModelContext) throws {
        let calendar = LedgerFormat.calendar
        let now = Date()
        var draft = RecurringDraft(entry: EntryDraft(amount: 753, content: "Vé tháng"),
                                   day: calendar.component(.day, from: now), start: now)
        let card = try CreditStore.save(CreditDraft(kind: .card, name: "Cloud", amount: 0), editing: nil, in: context)
        draft.entry.card = .credit(card)
        let key = try RecurringStore.save(draft, editing: nil, in: context)
        do {
            try AfterSave.attempt(in: context) { () throws -> Void in
                try RecurringStore.deletingCard(.credit(card), in: context)
                guard let template = try context.fetch(FetchDescriptor<StoredRecurring>()).first
                else { fatalError("Missing recurring template") }
                let wallet = StoredAsset(name: "Ví Lá", colorIndex: 0, sortOrder: 0)
                context.insert(wallet)
                template.asset = wallet
                guard let ready = try RecurringStore.waiting(in: context).first,
                      ready.paymentCardName == wallet.name, !ready.needsSheet
                else { fatalError("Missing recurring wallet") }
                wallet.usesGoldTrades = true
                guard try RecurringStore.occurrence(ready.id, in: context).needsSheet
                else { fatalError("Unavailable wallet bypassed recurring review") }
                throw AssetError.save
            }
        } catch AssetError.save {}
        guard !context.hasChanges else { fatalError("Card removal left pending changes") }
        let pending = StoredNotice(manualAt: now)
        context.insert(pending)
        do {
            let notice = BankNotice(source: .techcombank, title: "- VND 200", subtitle: "", body: "", receivedAt: now)
            try NoticeStore.record(notice, id: UUID().uuidString, in: context)
            fatalError("Inbox replay saved an unrelated insert")
        } catch NoticeError.rawSave {}
        do {
            try CreditStore.delete(id: card, in: context)
            fatalError("Deleted a card with an unrelated insert pending")
        } catch AssetError.save {}
        guard context.insertedModelsArray.contains(where: { $0 === pending })
        else { fatalError("Discarded an unrelated insert") }
        try AfterSave.saveOnly(context)
        guard try RecurringStore.load(in: context).first?.draft.entry.card == .credit(card)
        else { fatalError("Failed deletion detached a recurring card") }
        try NoticeStore.delete(pending, in: context)
        guard let linked = try RecurringStore.waiting(in: context).first,
              linked.paymentCardName == "Cloud", !linked.needsSheet
        else { fatalError("Missing recurring payment card") }
        try CreditStore.delete(id: card, in: context)
        draft.entry.card = .none
        guard let due = try RecurringStore.waiting(in: context).first, due.needsSheet, due.paymentCardName == nil
        else { fatalError("Deleted card bypassed recurring review") }
        let count = try context.fetchCount(FetchDescriptor<StoredNotice>())
        var duplicate = due.entry
        duplicate.amount = 85
        duplicate.date = now
        do {
            try RecurringStore.record(due.id, entry: duplicate, in: context)
            fatalError("Recurring entry bypassed the bank duplicate warning")
        } catch EntryError.confirm {}
        guard try RecurringStore.waiting(in: context).first?.id == due.id,
              try context.fetchCount(FetchDescriptor<StoredNotice>()) == count
        else { fatalError("Rejected recurring entry consumed its month") }
        try RecurringStore.record(due.id, entry: due.entry, in: context)
        do {
            try RecurringStore.record(due.id, entry: due.entry, in: context)
            fatalError("Saved one occurrence twice")
        } catch EntryError.unavailable {}
        draft.start = Ledger.month(of: now, calendar: calendar)
        draft.day = 1
        try RecurringStore.save(draft, editing: key, in: context)
        guard try context.fetchCount(FetchDescriptor<StoredNotice>()) == count + 1,
              try RecurringStore.waiting(in: context).isEmpty
        else { fatalError("Changing the day reopened a handled month") }
        let prior = Report.shift(draft.start, by: -1, period: .month, calendar: calendar)
        draft.start = prior
        draft.entry.amount = nil
        try RecurringStore.save(draft, editing: key, in: context)
        guard let late = try RecurringStore.waiting(in: context).first, late.entry.date == prior,
              late.entry.amount == nil else { fatalError("Missing earlier cycle") }
        try RecurringStore.skip(late.id, in: context)
        guard try RecurringStore.waiting(in: context).isEmpty,
              try context.fetchCount(FetchDescriptor<StoredNotice>()) == count + 1
        else { fatalError("Skipping a month added a row or left the month open") }
    }

    static func seedGap(in context: ModelContext) throws {
        let now = Date()
        let first = BankNotice(source: .techcombank, title: "+ VND 500,000", subtitle: "",
                               body: "TK: 0000\nSố dư: VND 3,000,000\nQuỹ đi chơi",
                               receivedAt: now.addingTimeInterval(-7200))
        let last = BankNotice(source: .techcombank, title: "- VND 45,000", subtitle: "",
                              body: "TK: 0000\nSố dư: VND 2,705,000\nBữa sáng", receivedAt: now)
        try NoticeStore.record(first, in: context)
        try NoticeStore.record(last, in: context)
    }

    private static func checkGaps(in context: ModelContext) throws {
        try seedGap(in: context)
        guard let gap = try MissingNoticeStore.gaps(in: context).first, gap.difference == -250_000,
              let before = try EntryStore.cards(in: context).first(where: { $0.isAutomatic })
        else { fatalError("Gap not found") }
        let id = try MissingNoticeStore.record(gap, in: context)
        let row = try EntryStore.record(id, in: context)
        let first = try EntryStore.record(gap.previousID, in: context)
        let last = try EntryStore.record(gap.nextID, in: context)
        guard row.receivedAt > first.receivedAt, row.receivedAt < last.receivedAt,
              row.amount == 250_000, row.direction == Direction.outgoing.rawValue, NoticeSnapshot(row).isCounted,
              try MissingNoticeStore.gaps(in: context).isEmpty,
              try EntryStore.cards(in: context).first(where: { $0.id == before.id })?.amount == before.amount
        else { fatalError("Gap was posted twice or left open") }
        try NoticeStore.delete(row, in: context)

        let balance = last.balance
        last.balance = 2_910_000
        try AfterSave.saveOnly(context)
        let debit = EntryDraft(amount: 45_000, date: gap.date, card: .asset(before.id))
        let warnings = try EntryStore.warnings(for: debit, editing: nil, in: context)
        let debitID = try EntryStore.save(debit, editing: nil, accepting: warnings, in: context)
        let matched = try EntryStore.record(debitID, in: context)
        guard matched.coveredAt == last.receivedAt,
              try MissingNoticeStore.gaps(in: context).first?.difference == -45_000
        else { fatalError("Matched debit also explained a gap") }
        try NoticeStore.delete(matched, in: context)

        last.balance = 3_205_000
        try AfterSave.saveOnly(context)
        guard let cash = try EntryStore.cards(in: context).first(where: { $0.role == .cash }),
              try MissingNoticeStore.gaps(in: context).first?.difference == 250_000
        else { fatalError("Missing deposit gap") }
        try AssetStore.setAmount(500_000, id: cash.id, in: context)
        let move = EntryDraft(amount: 250_000, date: gap.date, card: .asset(cash.id), targetCardID: before.id)
        let moveID = try EntryStore.save(move, editing: nil, accepting: [], in: context)
        guard try MissingNoticeStore.gaps(in: context).isEmpty else { fatalError("Incoming move left a gap") }
        try NoticeStore.delete(EntryStore.record(moveID, in: context), in: context)

        last.balance = balance
        let date = first.receivedAt
        first.receivedAt = last.receivedAt
        try AfterSave.saveOnly(context)
        guard let tied = try MissingNoticeStore.gaps(in: context).first else { fatalError("Missing tied gap") }
        let correction = try MissingNoticeStore.record(tied, in: context)
        guard try MissingNoticeStore.gaps(in: context).isEmpty else { fatalError("Tied gap left open") }
        var edit = try EntryStore.draft(for: correction, in: context)
        edit.date = tied.date.addingTimeInterval(-40 * 86_400)
        try EntryStore.save(edit, editing: correction, accepting: [], in: context)
        guard try MissingNoticeStore.gaps(in: context).contains(tied) else { fatalError("Moved correction hid gap") }
        first.receivedAt = date
        try AfterSave.saveOnly(context)
        try MissingNoticeStore.ignore(gap, in: context)
        guard try MissingNoticeStore.gaps(in: context).isEmpty else { fatalError("Ignored gap reopened") }
    }

    static func populate(_ screen: DemoScreen, in context: ModelContext) throws -> Bool {
        let calendar = LedgerFormat.calendar, now = Date()
        switch screen {
        case .syncCheck:
            Task { await SyncCheck.run() }
            return true
        case .migrate:
            do { try checkMigration() } catch { fatalError("1.5 migration checks failed: \(error)") }
            return false
        case .budgets, .budgetForm:
            let purchases: [(String, Int64, String)] = [
                ("an-uong", 1_680_000, "Đi chợ"), ("di-lai", 640_000, "Vé xe"),
                ("hoa-don", 1_150_000, "Tiền điện"), ("nha-o", 3_500_000, "Tiền nhà")
            ]
            for (id, amount, memo) in purchases {
                let entry = EntryDraft(amount: amount, categoryID: id, content: memo)
                try EntryStore.save(entry, editing: nil, accepting: [], in: context)
            }
            try BudgetStore.set(limit: 9_000_000, categoryID: nil, in: context)
            try BudgetStore.set(limit: 2_000_000, categoryID: "an-uong", in: context)
            try BudgetStore.set(limit: 1_000_000, categoryID: "hoa-don", in: context)
            try BudgetStore.set(limit: 1_500_000, categoryID: "di-lai", in: context)
        case .categoryRule, .categoryRules:
            _ = try cafe(3, in: context)
            _ = try cafe(1, in: context)
            let id = try cafe(0, in: context)
            try EntryStore.setCategory("an-uong", id: id, in: context)
            if screen == .categoryRules, let offer = try CategoryRuleStore.suggestion(for: id, in: context) {
                try CategoryRuleStore.accept(offer, fillEarlier: true, in: context)
            }
        case .missingNotice:
            try seedGap(in: context)
        case .recurring, .recurringForm, .waiting:
            let start = Ledger.month(of: now, calendar: calendar)
            let day = calendar.component(.day, from: now)
            let card = try EntryStore.newDraft(in: context).card
            if case .asset(let id) = card { try AssetStore.setAmount(9_000_000, id: id, in: context) }
            let rent = EntryDraft(amount: 3_500_000, categoryID: "nha-o", content: "Tiền nhà", card: card)
            let power = EntryDraft(categoryID: "hoa-don", content: "Tiền điện", card: card)
            let pay = EntryDraft(direction: .incoming, amount: 15_000_000, categoryID: "luong",
                                 content: "Lương tháng", card: card)
            try RecurringStore.save(RecurringDraft(entry: rent, day: 1, start: start), editing: nil, in: context)
            try RecurringStore.save(RecurringDraft(entry: power, day: day, start: start), editing: nil, in: context)
            try RecurringStore.save(RecurringDraft(entry: pay, day: 28, start: start), editing: nil, in: context)
        case .netWorth:
            let vietnam = LedgerFormat.vietnamCalendar
            let today = vietnam.startOfDay(for: now)
            guard let card = try EntryStore.cards(in: context).first(where: { !$0.isAutomatic })
            else { throw AssetError.missing }
            try AssetStore.setAmount(98_000_000, id: card.id, in: context)
            for offset in stride(from: 420, through: 3, by: -3) {
                guard let date = vietnam.date(byAdding: .day, value: -offset, to: today) else { continue }
                let wave = Int64(sin(Double(offset) / 9) * 3_500_000)
                let assets = 108_000_000 - Int64(offset) * 85_000 + wave
                let totals = CreditTotals(debts: 12_000_000, lent: 2_000_000, assets: assets)
                context.insert(DailyTotal(day: date, totals: totals))
            }
            try AfterSave.saveOnly(context)
        default: return false
        }
        return true
    }
}
#endif
