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
        guard screen == .detailManual || screen == .reportCategory else { return }
        let samples: [(String, Int64, String)] = [
            ("an-uong", 85_000, "Bữa trưa"), ("nha-o", 4_500_000, "Tiền nhà"),
            ("an-uong", 1_250_000, "Đi chợ"), ("di-lai", 720_000, "Đi lại"),
            ("hoa-don", 450_000, "Tiền điện")
        ]
        for (category, amount, memo) in samples {
            draft.amount = amount
            draft.content = memo
            draft.categoryID = category
            try EntryStore.save(draft, editing: nil, acceptingWarnings: false, in: context)
            if screen == .detailManual { break }
        }
    }

    static func checkMigration(in context: ModelContext) throws {
        guard let card = try EntryStore.cards(in: context).first(where: { !$0.isAutomatic })
        else { fatalError("Missing manual card") }
        let category = try EntryStore.addCategory(name: "Thử", direction: .incoming, in: context)
        var draft = EntryDraft(direction: .incoming, amount: 100, categoryID: category.id, card: .asset(card.id))
        let id = try EntryStore.save(draft, editing: nil, acceptingWarnings: false, in: context)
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
            try EntryStore.save(draft, editing: id, acceptingWarnings: false, in: context)
            guard row.card?.amount == 500, row.categoryID == nil else { fatalError("Lost typed balance") }
        }
        try NoticeStore.delete(row, in: context)
        guard try EntryStore.cards(in: context).first(where: { $0.id == card.id })?.amount == 500
        else { fatalError("Deletion changed corrected balance") }
        guard try EntryStore.newDraft(in: context).card == .asset(card.id) else { fatalError("Last card lost") }
        try AssetStore.setAmount(card.amount, id: card.id, in: context)
        try checkCompletion(in: context)
    }

    private static func checkCompletion(in context: ModelContext) throws {
        func capture(_ bank: BankSource, title: String) throws -> StoredNotice {
            let notice = StoredNotice(BankNotice(source: bank, title: title, subtitle: "", body: "Gốc", receivedAt: Date()))
            context.insert(notice)
            try context.save()
            try NoticeStore.process(notice, in: context)
            return notice
        }
        let momo = try capture(.momo, title: "Thanh toán")
        var draft = try EntryStore.draft(for: momo.persistentModelID, in: context)
        draft.card = .none
        draft.amount = 123
        draft.categoryID = "di-lai"
        try EntryStore.save(draft, editing: momo.persistentModelID, acceptingWarnings: false, in: context)
        try NoticeStore.process(momo, in: context)
        let bank = try capture(.techcombank, title: "- VND 123")
        guard momo.body == "Gốc", momo.source == "momo", NoticeSnapshot(momo).isCounted,
              bank.possibleDuplicate, !NoticeSnapshot(bank).isCounted,
              try EntryStore.warnings(for: draft, editing: nil, in: context) == [.possibleDuplicate(NoticeSnapshot(bank))]
        else { fatalError("Completion or duplicate check failed") }
        let second = try capture(.techcombank, title: "- VND 123")
        guard NoticeSnapshot(second).isCounted else { fatalError("One entry hid two payments") }
        try NoticeStore.delete(second, in: context)
        try EntryStore.countDuplicate(id: bank.persistentModelID, in: context)
        guard NoticeSnapshot(bank).isCounted else { fatalError("Duplicate override failed") }
        try NoticeStore.delete(bank, in: context)
        let last = try capture(.techcombank, title: "- VND 123")
        guard !NoticeSnapshot(last).isCounted else { fatalError("Repeat of an entry was counted") }
        try NoticeStore.delete(momo, in: context)
        guard NoticeSnapshot(last).isCounted else { fatalError("Payment lost with its manual entry") }
        try NoticeStore.delete(last, in: context)
    }
}
#endif
