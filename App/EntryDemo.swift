#if DEBUG
import CashCore
import Foundation
import SwiftData

@MainActor
enum EntryDemo {
    static func checkWidgetRouter() throws {
        let router = QuickEntryRouter.shared
        let bill = URL(string: "cashmanagement://entry/hoa-don")!
        let income = URL(string: "cashmanagement://entry/thu-nhap")!
        router.handle(bill)
        router.handle(income)
        router.handle(URL(string: "cashmanagement://entry/luong")!)
        guard router.target == nil, router.hasPendingShortcut else { fatalError("Widget opened too soon") }
        router.markViewReady()
        router.openPendingShortcut()
        guard let first = router.target, case .new = first.mode,
              let link = first.link, link.direction == .incoming, link.categoryID == nil,
              !router.hasPendingShortcut else { fatalError("Expected only the latest widget choice") }
        router.handle(bill)
        guard router.target?.id == first.id, !router.hasPendingShortcut else { fatalError("Replaced draft") }
        router.target = nil

        let edit = QuickEntryTarget(mode: .edit(StoredNotice(manualAt: Date()).persistentModelID))
        router.target = edit
        router.handle(bill)
        router.openPendingShortcut()
        guard router.target?.id == edit.id, router.hasPendingShortcut else { fatalError("Replaced edit") }
        router.target = nil
        try router.queue(ScreenCapture(reading: nil))
        router.openPendingShortcut()
        guard router.target?.capture != nil, router.target?.link == nil, router.hasPendingShortcut
        else { fatalError("Mixed widget choice with capture") }
        router.target = nil
        router.openPendingShortcut()
        guard router.target?.link?.categoryID == "hoa-don", router.target?.capture == nil,
              !router.hasPendingShortcut else { fatalError("Lost widget choice after capture") }
        router.target = nil

        router.handle(income)
        router.requestForm()
        router.openPendingShortcut()
        guard let plain = router.target, plain.link == nil, !router.hasPendingShortcut
        else { fatalError("Shortcut kept an old widget choice") }
        router.target = nil
        router.handle(income)
        router.openNew()
        guard let blank = router.target, blank.link == nil, !router.hasPendingShortcut
        else { fatalError("Plus button left a widget form waiting") }
        router.target = nil
    }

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
        let before = AfterSave.revision
        let category = try EntryStore.addCategory(name: "Thử", direction: .incoming, in: context)
        guard AfterSave.revision == before + 1 else { fatalError("Expected one category refresh") }

        let invalid = StoredNotice(manualAt: Date())
        invalid.isManual = false
        invalid.processed = false
        context.insert(invalid)
        do {
            try NoticeStore.process(invalid, in: context)
            fatalError("Accepted an unknown notice source")
        } catch NoticeError.resultSave {}
        guard !context.hasChanges, AfterSave.revision == before + 1 else {
            fatalError("Rolled back notice refreshed the ledger")
        }

        var draft = EntryDraft(direction: .incoming, amount: 100, categoryID: category.id, card: .asset(card.id))
        let id = try EntryStore.save(draft, editing: nil, accepting: [], in: context)
        guard AfterSave.revision == before + 2 else { fatalError("Expected one entry refresh") }
        guard let row = try NoticeSnapshotQueries.fetchRecord(id: id, in: context),
              row.card?.amount == card.amount, try balance(card.id, in: context) == card.amount + 100,
              row.categoryID == category.id, row.isManual else {
            fatalError("Entry failed after migration")
        }
        try EntryStore.deleteCategory(id: category.id, in: context)
        guard row.categoryID == nil, row.categoryName == nil else { fatalError("Deleted category still in use") }
        draft.categoryID = nil
        let entered = row.enteredAt
        let beforeBalance = AfterSave.revision
        try AssetStore.setAmount(500, id: card.id, in: context)
        guard AfterSave.revision == beforeBalance + 1 else { fatalError("Expected one wallet refresh") }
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
        try checkCredits(wallet: card.id, in: context)
        if let backupFixture { try checkBackup(backupFixture, in: context) }
    }

    static func checkCardMoves(in context: ModelContext) throws {
        guard let source = try EntryStore.cards(in: context).first(where: { $0.role == .cash }) else {
            fatalError("Missing cash card")
        }
        let first = try AssetStore.add(name: "Ví một", in: context)
        let second = try AssetStore.add(name: "Ví hai", in: context)
        var draft = EntryDraft(amount: 100, categoryID: "di-lai", card: .asset(source.id), targetCardID: first)
        let row = try save(draft, in: context)
        let snapshot = NoticeSnapshot(row)
        let history = try CardHistory.load(first, limit: 10, now: Date(), calendar: LedgerFormat.calendar, in: context)
        guard history.entries.first === row, !history.month.hasCountedItems, row.categoryID == nil,
              row.transferKind == Transfer.betweenCards.rawValue, row.otherCard?.persistentModelID == first,
              try balance(source.id, in: context) == source.amount - 100, try balance(first, in: context) == 100
        else { fatalError("Wrong move or target history") }
        let expense = EntryDraft(amount: 30, card: .asset(first))
        guard try EntryStore.preview(expense, editing: nil, in: context) == .remaining(70)
        else { fatalError("Xem trước thiếu tiền chuyển đến") }
        draft = try EntryStore.draft(for: row.persistentModelID, in: context)
        let posting = row.postingRow
        try EntryStore.save(draft, editing: row.persistentModelID, accepting: [], in: context)
        guard NoticeSnapshot(row) == snapshot, row.postingRow == posting, !context.hasChanges
        else { fatalError("Lưu lại làm thay đổi giao dịch chuyển thẻ") }
        draft.targetCardID = second
        try EntryStore.save(draft, editing: row.persistentModelID, accepting: [], in: context)
        guard !snapshot.isSameEntry(as: NoticeSnapshot(row)), try balance(first, in: context) == 0,
              try balance(second, in: context) == 100 else { fatalError("Stale move undo") }
        try NoticeStore.delete(row, in: context)
        guard try balance(source.id, in: context) == source.amount, try balance(second, in: context) == 0
        else { fatalError("Move undo lost a posting") }
    }

    private static func checkCredits(wallet: PersistentIdentifier, in context: ModelContext) throws {
        try AssetStore.setAmount(10_000, id: wallet, in: context)
        let base = try CreditStore.totals(in: context)
        func owed(_ id: PersistentIdentifier) throws -> Int64? {
            try CreditStore.draft(for: id, in: context).amount
        }
        let tooMuch = CreditDraft(kind: .lent, name: "Minh", amount: 10_001, openingCard: .asset(wallet))
        do {
            try CreditStore.save(tooMuch, editing: nil, in: context)
            fatalError("Unconfirmed overdraft saved")
        } catch EntryError.confirm {}
        guard !context.hasChanges, try CreditStore.load(in: context).isEmpty,
              try balance(wallet, in: context) == 10_000 else { fatalError("Partial opening") }

        let loan = try CreditStore.save(CreditDraft(kind: .loan, name: "Xe", amount: 1_500, openingCard: .asset(wallet)),
                                        editing: nil, in: context)
        let stored = try CreditStore.find(loan, in: context)
        guard stored.typed == 0, stored.entries?.count == 1, let opening = stored.entries?.first,
              opening.transferKind == Transfer.borrow.rawValue, let linked = opening.creditAt, linked > stored.typedAt,
              try owed(loan) == 1_500, try balance(wallet, in: context) == 11_500 else { fatalError("Wrong opening") }
        let card = try CreditStore.save(CreditDraft(kind: .card, name: "VIB", amount: 0), editing: nil, in: context)
        let purchase = EntryDraft(amount: 900, date: Date().addingTimeInterval(-86_400), card: .credit(card))
        guard try EntryStore.preview(purchase, editing: nil, in: context) == .owed(900) else { fatalError("Preview") }
        let buy = try save(purchase, in: context)
        let refundDraft = EntryDraft(direction: .incoming, amount: 100, card: .credit(card))
        guard try EntryStore.preview(refundDraft, editing: nil, in: context) == .owed(800)
        else { fatalError("Xem trước thiếu giao dịch mua trước đó") }
        let refund = try save(refundDraft, in: context)
        guard buy.card == nil, NoticeSnapshot(buy).isCounted, NoticeSnapshot(refund).isCounted,
              try owed(card) == 800, try balance(wallet, in: context) == 11_500 else { fatalError("Card posting") }

        var move = try CreditStore.newMove(for: card, in: context)
        guard move.card == .asset(wallet) else { fatalError("Lost wallet preference") }
        move.amount = 250
        let payment = try CreditStore.record(move, accepting: [], in: context)
        var edit = try EntryStore.draft(for: payment, in: context)
        edit.amount = 300
        try EntryStore.save(edit, editing: payment, accepting: [], in: context)
        let manual = try EntryStore.record(payment, in: context)
        guard manual.credit?.persistentModelID == card, NoticeSnapshot(manual).rowTitle == "Trả nợ, VIB",
              !NoticeSnapshot(manual).isCounted, try balance(wallet, in: context) == 11_200,
              try owed(card) == 500 else { fatalError("Payment edit lost its transfer") }
        let bank = try capture(.techcombank, title: "- VND 300", in: context)
        try CreditStore.link(notice: bank.persistentModelID, to: card, in: context)
        guard bank.matchesEntry, bank.possibleDuplicate, try owed(card) == 500 else { fatalError("Double payment") }
        try NoticeStore.delete(manual, in: context)
        guard !bank.possibleDuplicate, !NoticeSnapshot(bank).isCounted, try owed(card) == 500,
              try balance(wallet, in: context) == 11_500 else { fatalError("Lost matched payment") }
        try CreditStore.link(notice: bank.persistentModelID, to: nil, in: context)
        guard NoticeSnapshot(bank).isCounted, try owed(card) == 800 else { fatalError("Unlink failed") }
        var correction = try CreditStore.draft(for: card, in: context)
        correction.amount = 400
        try CreditStore.save(correction, editing: card, in: context)
        try CreditStore.link(notice: bank.persistentModelID, to: card, in: context)
        guard try owed(card) == 400 else { fatalError("Relinking an older notice changed the correction") }
        try CreditStore.delete(id: card, in: context)
        guard bank.credit == nil, NoticeSnapshot(bank).transfer == .payDebt, !NoticeSnapshot(bank).isCounted,
              NoticeSnapshot(buy).isCounted else { fatalError("Deletion reclassified payments") }

        let lent = try CreditStore.save(CreditDraft(kind: .lent, name: "Minh", amount: 1_200, openingCard: .asset(wallet)),
                                        editing: nil, in: context)
        for amount in [Int64(200), 300] {
            let collection = CreditMoveDraft(creditID: lent, transfer: .collect, amount: amount, card: .asset(wallet))
            try CreditStore.record(collection, accepting: [], in: context)
        }
        guard try owed(lent) == 700, try balance(wallet, in: context) == 10_800,
              try CreditStore.entries(of: lent, in: context).count == 3 else { fatalError("Partial collections") }
        let plan = InstallmentPlan(price: 1_200, cashPrice: 1_200, downPayment: 0, months: 3, monthlyRate: 0,
                                   method: .flat, upfrontFee: .amount(0), monthlyFee: 10)
        let draft = CreditDraft(kind: .loan, name: "Máy tính", schedule: .monthly(dueDay: 10, statementDay: nil),
                                plan: plan, paidPeriods: 1)
        let id = try CreditStore.save(draft, editing: nil, in: context)
        let part = CreditMoveDraft(creditID: id, transfer: .payDebt, amount: 100)
        let first = try CreditStore.record(part, accepting: [], in: context)
        let row = try EntryStore.record(first, in: context)
        guard NoticeSnapshot(row).transfer == .payDebt, try owed(id) == 720 else { fatalError("Instalment transfer") }
        var settings = try CreditStore.draft(for: id, in: context)
        settings.paymentsAreSpending = true
        settings.spendingCategoryID = "mua-sam"
        try CreditStore.save(settings, editing: id, in: context)
        let rest = CreditMoveDraft(creditID: id, transfer: .payDebt, amount: 310)
        try CreditStore.record(rest, accepting: [], in: context)
        let payments = try CreditStore.entries(of: id, in: context)
        guard payments.count == 2, payments.allSatisfy({ $0.isCounted && $0.categoryID == "mua-sam" }),
              try owed(id) == 410, try CreditStore.draft(for: id, in: context).paidPeriods == 2
        else { fatalError("Instalment spending or progress") }
        settings = try CreditStore.draft(for: id, in: context)
        settings.paymentsAreSpending = false
        try CreditStore.save(settings, editing: id, in: context)
        let totals = try CreditStore.totals(in: context)
        let history = try context.fetch(FetchDescriptor<DailyTotal>())
        guard try CreditStore.entries(of: id, in: context).allSatisfy({ $0.transfer == .payDebt && !$0.isCounted }),
              totals == CreditTotals(debts: 1_910, lent: 700, assets: base.assets + 800),
              totals.net == base.assets - 410, history.count == 1, let daily = history.first,
              daily.day == LedgerFormat.vietnamCalendar.startOfDay(for: Date()),
              daily.debts == totals.debts, daily.lent == totals.lent, daily.assets == totals.assets
        else { fatalError("Credit or daily totals") }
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
                let empty = folder.appendingPathComponent("empty.sqlite")
                try Data().write(to: empty)
                do {
                    _ = try BackupArchive.seal(store: empty, key: key)
                    fatalError("Sealed SQLite without store metadata")
                } catch BackupError.damaged {}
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
            guard try SheetSync.hasLocalData(in: other) else { fatalError("Missed migrated rows") }
            let fresh = try NoticeStore.openStore(at: folder.appendingPathComponent("fresh.store"))
            let test = fresh.mainContext
            _ = try AssetStore.load(in: test)
            guard try !SheetSync.hasLocalData(in: test) else { fatalError("Counted untouched cards") }
            guard let first = try test.fetch(assets).first else { fatalError("Missing starter card") }
            first.updatedAt = Date()
            try AfterSave.saveOnly(test)
            guard try SheetSync.hasLocalData(in: test) else { fatalError("Ignored entered zero balance") }
            first.updatedAt = nil
            try AfterSave.saveOnly(test)
            let notice = BankNotice(source: .momo, title: "Đã nhận 200.000đ", subtitle: "", body: "",
                                    receivedAt: Date())
            let raw = StoredNotice(notice)
            let id = UUID().uuidString
            raw.syncID = id
            test.insert(raw)
            try AfterSave.saveOnly(test)
            // A crash after the raw save and one after processing must both be safe.
            try NoticeStore.record(notice, id: id, in: test)
            try NoticeStore.record(notice, id: id, in: test)
            let replayed = try test.fetch(notices)
            guard replayed.count == 1, replayed.first?.processed == true, replayed.first?.syncID == id,
                  try SheetSync.hasLocalData(in: test) else { fatalError("Inbox replay lost or duplicated a notice") }
            let unknown = NoticeSnapshot(raw)
            guard unknown.rowTitle(hidingAmounts: true) == "Thông báo chưa đọc được",
                  !LedgerQuery(text: "Đã nhận").matches(unknown, hidingAmounts: true)
            else { fatalError("Exposed bank title") }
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
        let saved = NoticeSnapshot(debit)
        let correction = try capture(.techcombank, title: "- VND 80,000", body: "Số dư: VND 500,000", in: context)
        guard saved.isSameEntry(as: NoticeSnapshot(debit)), correction.matchesEntry, try balance(bank.id, in: context) == 500_000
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
        try AssetStore.setHoldings([.gold(chi: 1)], id: card.id, in: context)
        do {
            try AssetStore.setHoldings([], id: card.id, in: context)
            fatalError("Missing quote froze an unknown value")
        } catch AssetError.missingPrice {}
        try AssetStore.apply(11_920_000, mode: .set, id: card.id, in: context)
        guard asset.holdingsData == nil, try balance(card.id, in: context) == 11_920_000
        else { fatalError("Missing quote blocked a typed amount") }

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
        let before = AfterSave.revision
        context.insert(notice)
        try AfterSave.saveOnly(context)
        try NoticeStore.process(notice, in: context)
        guard AfterSave.revision == before + 1 else { fatalError("Expected one notice refresh") }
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
        guard momo.missingTemplate, momo.templateVersion == BankSource.momo.profile.templateVersion else {
            fatalError("Missing template version")
        }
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
