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

    static func checkMigration(in context: ModelContext) throws {
        guard let card = try EntryStore.cards(in: context).first(where: { !$0.isAutomatic })
        else { fatalError("Missing manual card") }
        let category = try EntryStore.addCategory(name: "Thử", direction: .incoming, in: context)
        var draft = EntryDraft(direction: .incoming, amount: 100, categoryID: category.id, card: .asset(card.id))
        let id = try EntryStore.save(draft, editing: nil, accepting: [], in: context)
        guard let row = try NoticeSnapshotQueries.fetchRecord(id: id, in: context),
              row.card?.amount == card.amount, try balance(card.id, in: context) == card.amount + 100,
              row.categoryID == category.id, row.isManual else {
            fatalError("Entry failed after migration")
        }
        try EntryStore.deleteCategory(id: category.id, in: context)
        guard row.categoryID == nil, row.categoryName == nil else { fatalError("Deleted category still in use") }
        draft.categoryID = nil
        let entered = row.enteredAt
        try AssetStore.setAmount(500, id: card.id, in: context)
        for amount in [Int64(200), 300] {
            draft.amount = amount
            try EntryStore.save(draft, editing: id, accepting: [], in: context)
            guard try balance(card.id, in: context) == 500, row.enteredAt == entered, row.cardDelta == amount,
                  row.categoryID == nil else { fatalError("Lost typed balance") }
        }
        try NoticeStore.delete(row, in: context)
        guard try EntryStore.cards(in: context).first(where: { $0.id == card.id })?.amount == 500
        else { fatalError("Deletion changed corrected balance") }
        guard try EntryStore.newDraft(in: context).card == .asset(card.id) else { fatalError("Last card lost") }
        try checkWallet(card: card, in: context)
        try checkBank(in: context)
        try checkOverride(in: context)
        try checkWindows(in: context)
        try checkCompletion(card: card, in: context)
        try checkGoldLink(in: context)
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

    private static func balance(_ id: PersistentIdentifier, in context: ModelContext) throws -> Int64 {
        guard let asset = try AssetStore.load(in: context).first(where: { $0.id == id }) else { throw AssetError.missing }
        return asset.amount
    }

    private static func checkBank(in context: ModelContext) throws {
        guard let bank = try EntryStore.cards(in: context).first(where: { $0.isAutomatic }) else { return }
        try AssetStore.setAmount(0, id: bank.id, in: context)
        let credit = try save(EntryDraft(direction: .incoming, amount: 100_000, card: .asset(bank.id)), in: context)
        let debit = try save(EntryDraft(amount: 80_000, card: .asset(bank.id)), in: context)
        try NoticeStore.delete(credit, in: context)
        let correction = try capture(.techcombank, title: "- VND 80,000", body: "Số dư: VND 500,000", in: context)
        guard correction.matchesEntry, try balance(bank.id, in: context) == 500_000
        else { fatalError("Matched bank balance ignored") }
        try NoticeStore.delete(correction, in: context)
        guard try balance(bank.id, in: context) == 0 else { fatalError("Lost fallback after bank deletion") }
        try NoticeStore.delete(debit, in: context)
        guard try balance(bank.id, in: context) == 0 else { fatalError("Bank deletion created money") }
        try checkPartialEdit(card: bank, in: context)
    }

    private static func checkWallet(card: AssetSnapshot, in context: ModelContext) throws {
        try AssetStore.setAmount(0, id: card.id, in: context)
        let income = EntryDraft(direction: .incoming, amount: 100_000, card: .asset(card.id))
        let expense = EntryDraft(amount: 80_000, card: .asset(card.id))
        for incomeFirst in [true, false] {
            let credit = try save(income, in: context)
            let debit = try save(expense, in: context)
            let entered = credit.enteredAt
            for amount in [Int64(70_000), 100_000] {
                var edited = income
                edited.amount = amount
                let warnings = try EntryStore.warnings(for: edited, editing: credit.persistentModelID, in: context)
                try EntryStore.save(edited, editing: credit.persistentModelID, accepting: warnings, in: context)
                guard credit.enteredAt == entered, credit.card?.amount == 0,
                      try balance(card.id, in: context) == (amount == 70_000 ? 0 : 20_000)
                else { fatalError("Editing income changed the anchor or created money") }
            }
            try NoticeStore.delete(incomeFirst ? credit : debit, in: context)
            guard try balance(card.id, in: context) == (incomeFirst ? 0 : 100_000)
            else { fatalError("Wrong balance after first deletion") }
            try NoticeStore.delete(incomeFirst ? debit : credit, in: context)
            guard try balance(card.id, in: context) == 0 else { fatalError("Deletion created money") }
        }
        let other = try AssetStore.add(name: "Ví khác", in: context)
        let credit = try save(income, in: context)
        let payment = try save(expense, in: context)
        var moved = income
        moved.card = .asset(other)
        let warnings = try EntryStore.warnings(for: moved, editing: credit.persistentModelID, in: context)
        try EntryStore.save(moved, editing: credit.persistentModelID, accepting: warnings, in: context)
        guard try balance(card.id, in: context) == 0, try balance(other, in: context) == 100_000
        else { fatalError("Moving income lost money") }
        try NoticeStore.delete(payment, in: context)
        guard try balance(card.id, in: context) == 0 else { fatalError("Moving income created money") }
        try NoticeStore.delete(credit, in: context)
        try AssetStore.delete(id: other, in: context)
        do {
            _ = try save(EntryDraft(amount: Portfolio.maximumAmount + 1), in: context)
            fatalError("Oversize entry accepted")
        } catch EntryError.amount {}
        try checkPartialEdit(card: card, in: context)
        try checkHoldings(card: card, in: context)
    }

    private static func checkPartialEdit(card: AssetSnapshot, in context: ModelContext) throws {
        try AssetStore.setAmount(30_000, id: card.id, in: context)
        var partial = EntryDraft(amount: 50_000, card: .asset(card.id))
        guard try EntryStore.preview(partial, editing: nil, in: context) == .missing(20_000)
        else { fatalError("Wrong missing amount") }
        let confirmed = try EntryStore.warnings(for: partial, editing: nil, in: context)
        let id = try EntryStore.save(partial, editing: nil, accepting: confirmed, in: context)
        guard let partialRow = try NoticeSnapshotQueries.fetchRecord(id: id, in: context),
              partialRow.cardDelta == -30_000, try balance(card.id, in: context) == 0
        else { fatalError("Wrong partial debit") }
        let entered = partialRow.enteredAt
        partial.content = "Đã sửa"
        guard try EntryStore.preview(partial, editing: id, in: context) == .remaining(0),
              try EntryStore.warnings(for: partial, editing: id, in: context).isEmpty
        else { fatalError("Memo edit repeated the overdraft warning") }
        let credit = try save(EntryDraft(direction: .incoming, amount: 100_000, card: .asset(card.id)), in: context)
        let correction = card.isAutomatic
            ? try capture(.techcombank, title: "- VND 1", body: "Số dư: VND 500,000", in: context) : nil
        guard try EntryStore.preview(partial, editing: id, in: context) == .remaining(card.isAutomatic ? 500_000 : 100_000)
        else { fatalError("Memo edit changed preview") }
        try EntryStore.save(partial, editing: id, accepting: [], in: context)
        if let correction { try NoticeStore.delete(correction, in: context) }
        guard partialRow.enteredAt == entered, partialRow.cardDelta == -30_000,
              try balance(card.id, in: context) == 100_000 else { fatalError("Memo edit changed debit") }
        try NoticeStore.delete(credit, in: context)
        try NoticeStore.delete(partialRow, in: context)
        guard try balance(card.id, in: context) == 30_000 else { fatalError("Partial debit created money") }
    }

    private static func checkHoldings(card: AssetSnapshot, in context: ModelContext) throws {
        try AssetStore.setAmount(12_000_000, id: card.id, in: context)
        let debit = try save(EntryDraft(amount: 80_000, card: .asset(card.id)), in: context)
        guard let asset = debit.card else { fatalError("Lost card") }
        let typedAt = asset.updatedAt
        try AssetStore.setHoldings([.gold(chi: 1)], id: card.id, in: context)
        try AssetStore.setHoldings([], id: card.id, in: context)
        guard asset.amount == 12_000_000, asset.updatedAt == typedAt,
              try balance(card.id, in: context) == 11_920_000 else { fatalError("Missing quote erased manual state") }

        let quote = StoredGoldDay(kind: .sjc, quote: GoldDay(day: Date(), buy: 150_000_000, sell: 151_000_000))
        context.insert(quote)
        try context.save()
        try AssetStore.setHoldings([.gold(chi: 1)], id: card.id, in: context)
        try AssetStore.setHoldings([], id: card.id, in: context)
        context.delete(quote)
        try NoticeStore.delete(debit, in: context)
        guard try balance(card.id, in: context) == 15_000_000 else { fatalError("Old expense changed frozen balance") }
    }

    private static func capture(_ bank: BankSource, title: String, body: String = "Gốc",
                                at date: Date = Date(), in context: ModelContext) throws -> StoredNotice {
        let notice = StoredNotice(BankNotice(source: bank, title: title, subtitle: "", body: body, receivedAt: date))
        context.insert(notice)
        try context.save()
        try NoticeStore.process(notice, in: context)
        return notice
    }

    private static func checkOverride(in context: ModelContext) throws {
        let start = Date().addingTimeInterval(-1_200)
        let manual = try save(EntryDraft(amount: 80_000, date: start.addingTimeInterval(-120)), in: context)
        let body = "TK: 1234\nSố dư: VND 500,000"
        let first = try capture(.techcombank, title: "- VND 80,000", body: body, at: start, in: context)
        let correction = try capture(.techcombank, title: "- VND 100,000", body: "TK: 1234\nSố dư: VND 400,000",
                                     at: start.addingTimeInterval(300), in: context)
        let arrival = start.addingTimeInterval(540)
        let second = try capture(.techcombank, title: "- VND 80,000", body: body, at: arrival, in: context)
        guard first.matchesEntry, second.possibleDuplicate, try AssetStore.bankBalance(in: context)?.amount == 400_000
        else { fatalError("Repeat replaced a newer bank correction") }
        try EntryStore.countDuplicate(id: first.persistentModelID, in: context)
        guard NoticeSnapshot(first).isCounted, !first.matchesEntry, second.matchesEntry,
              second.receivedAt == start, second.arrivedAt == arrival,
              try AssetStore.bankBalance(in: context)?.amount == 400_000
        else { fatalError("Override revived an old balance") }
        try NoticeStore.delete(first, in: context)
        guard second.matchesEntry, second.receivedAt == start, try AssetStore.bankBalance(in: context)?.amount == 400_000
        else { fatalError("Deletion revived an old balance") }
        let third = try capture(.techcombank, title: "- VND 80,000", body: body,
                                at: start.addingTimeInterval(1_080), in: context)
        try NoticeStore.delete(manual, in: context)
        guard NoticeSnapshot(second).isCounted, third.possibleDuplicate, third.repeatGroup == second.repeatGroup,
              try AssetStore.bankBalance(in: context)?.amount == 400_000
        else { fatalError("Lost repeat chain after deletion") }
        for row in [second, third, correction] { try NoticeStore.delete(row, in: context) }
    }

    private static func checkWindows(in context: ModelContext) throws {
        let start = Date().addingTimeInterval(-100_000)
        let a = try save(EntryDraft(amount: 456, date: start), in: context)
        let b = try save(EntryDraft(amount: 456, date: start.addingTimeInterval(1_800)), in: context)
        let first = try capture(.techcombank, title: "- VND 456", at: start.addingTimeInterval(3_600), in: context)
        guard first.matchesEntry else { fatalError("No match for the first bank notice") }
        let second = try capture(.techcombank, title: "- VND 456", at: start.addingTimeInterval(87_300), in: context)
        guard first.matchesEntry, second.matchesEntry,
              first.possibleDuplicate, second.possibleDuplicate else { fatalError("Overlapping windows lost a match") }
        var changed = try EntryStore.draft(for: b.persistentModelID, in: context)
        changed.amount = 457
        try EntryStore.save(changed, editing: b.persistentModelID, accepting: [], in: context)
        guard NoticeSnapshot(second).isCounted, !second.matchesEntry, first.possibleDuplicate
        else { fatalError("Edit released the wrong notice") }
        changed.amount = 456
        let warnings = try EntryStore.warnings(for: changed, editing: b.persistentModelID, in: context)
        try EntryStore.save(changed, editing: b.persistentModelID, accepting: warnings, in: context)
        var edited = try EntryStore.draft(for: a.persistentModelID, in: context)
        edited.date = start.addingTimeInterval(91_800)
        let accepted = try EntryStore.warnings(for: edited, editing: a.persistentModelID, in: context)
        try EntryStore.save(edited, editing: a.persistentModelID, accepting: accepted, in: context)
        guard first.matchesEntry, second.matchesEntry else { fatalError("Date edit lost a valid assignment") }
        edited.direction = .incoming
        try EntryStore.save(edited, editing: a.persistentModelID, accepting: [], in: context)
        guard first.matchesEntry, NoticeSnapshot(second).isCounted else { fatalError("Direction edit lost a payment") }
        edited.direction = .outgoing
        let restored = try EntryStore.warnings(for: edited, editing: a.persistentModelID, in: context)
        try EntryStore.save(edited, editing: a.persistentModelID, accepting: restored, in: context)
        try NoticeStore.delete(a, in: context)
        guard first.matchesEntry, first.possibleDuplicate, NoticeSnapshot(second).isCounted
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
              momo.syncID != nil, momo.isManual, momo.enteredAt == nil,
              bank.matchesEntry, bank.possibleDuplicate, !NoticeSnapshot(bank).isCounted,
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
        try EntryStore.countDuplicate(id: bank.persistentModelID, in: context)
        guard bank.countedByUser, !bank.matchesEntry, NoticeSnapshot(bank).isCounted, second.matchesEntry
        else { fatalError("Duplicate override failed") }
        try NoticeStore.delete(second, in: context)
        guard NoticeSnapshot(bank).isCounted else { fatalError("Recount lost override") }
        try NoticeStore.delete(bank, in: context)
        let start = Date().addingTimeInterval(-1200)
        let first = try capture(.techcombank, title: "- VND 123", body: "Số dư: VND 900", at: start, in: context)
        let middle = StoredNotice(BankNotice(source: .techcombank, title: first.title, subtitle: "", body: first.body,
                                             receivedAt: start.addingTimeInterval(540)))
        middle.arrivedAt = nil // Unprocessed legacy row.
        context.insert(middle)
        try context.save()
        let last = try capture(.techcombank, title: first.title, body: first.body,
                               at: start.addingTimeInterval(1080), in: context)
        guard first.repeatGroup != last.repeatGroup else { fatalError("Joined distant notices") }
        try NoticeStore.process(middle, in: context)
        guard first.matchesEntry, !last.matchesEntry, last.possibleDuplicate,
              middle.arrivedAt == start.addingTimeInterval(540), first.repeatGroup == last.repeatGroup
        else { fatalError("Delayed processing failed to merge repeat groups") }
        try NoticeStore.delete(middle, in: context)
        guard last.possibleDuplicate else { fatalError("Lost group after deleting middle notice") }
        try NoticeStore.delete(first, in: context)
        guard last.matchesEntry, !NoticeSnapshot(last).isCounted, last.receivedAt == start
        else { fatalError("Repeat lost the first time or match") }
        try NoticeStore.delete(momo, in: context)
        guard NoticeSnapshot(last).isCounted else { fatalError("Payment lost with its manual entry") }
        try NoticeStore.delete(last, in: context)
    }
}
#endif
