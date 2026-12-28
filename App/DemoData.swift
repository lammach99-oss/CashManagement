#if DEBUG
import CashCore
import Foundation
import SwiftData
import UIKit

enum DemoScreen: String {
    case chartGold, chartCoin, chartFund, chartNoCapital, chartBank, capitalForm, amountMoved
    case balancePage, balancePick, balanceCard
    case screenA, screenB, screenUnknown, screenCheck, screenCard, screenNotices
    case syncUpdate, syncDamaged, syncTakeOver, syncProgress
    case syncOff, syncOn, syncJoin, syncAgain, syncFailed, syncCheck
    case list, detail, review, duplicate, empty, guide
    case budgets, budgetForm, categoryRule, categoryRules, missingNotice, recurring, recurringForm, waiting, netWorth
    case quickEntry, quickCalc, quickReview, entrySaved, reportCategory, detailManual, move, categoryFilter
    case wallet, entry, walletEmpty, manyAssets, migrate, cardOpen, cardOpenGold
    case goldEntry, coinEntry, goldHistory, goldRing
    case goldTrades, goldTradeForm
    case reportDay, reportPast, walletRing
    case report, reportQuarter, reportYear, sheetOff, sheetOn
    case creditDebts, creditLent, creditForm, creditDetail, creditPay, installment, creditEmpty
    case settings, backup, backupRestore, lock, walletHidden, transactionsHidden, creditHidden

    var hidesAmounts: Bool {
        switch self {
        case .walletHidden, .transactionsHidden, .creditHidden:
            return true
        default:
            return false
        }
    }

    // Reuse the base screen's tab routing and setup for screenshot variants.
    static var current: DemoScreen? {
        switch variant {
        case .reportDay, .reportPast: return .report
        case .chartGold: return .cardOpenGold
        case .chartBank: return .cardOpen
        case .walletRing, .chartCoin, .chartFund, .chartNoCapital, .capitalForm, .amountMoved: return .wallet
        default: return variant
        }
    }

    static var variant: DemoScreen? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-demoScreen"),
              arguments.indices.contains(index + 1) else { return nil }
        return DemoScreen(rawValue: arguments[index + 1])
    }

    /// Pictures of the last rows, to see that nothing stays under the bottom bar.
    static let showsEnd = ProcessInfo.processInfo.arguments.contains("-demoEnd")

    /// Tells the picture script that the data is loaded, its checks passed and the tabs are up.
    static func reportReady() {
        guard current != nil, current != .syncCheck, current != .screenCheck else { return }
        FileHandle.standardError.write(Data("demo-ready\n".utf8))
    }

    @MainActor
    private static func checkMovementInputs() {
        guard AmountEntrySheet.difference(from: 100, to: 125) == 25,
              AmountEntrySheet.difference(from: 100, to: 70) == -30,
              AmountEntrySheet.difference(from: 100, to: 100) == nil,
              AmountEntrySheet.difference(from: 100, to: nil) == nil else {
            fatalError("screenCheck: amount difference")
        }
        guard AmountEntrySheet.needsReveal(mode: .set, hidden: true),
              !AmountEntrySheet.needsReveal(mode: .add, hidden: true),
              !AmountEntrySheet.needsReveal(mode: .subtract, hidden: true),
              !AmountEntrySheet.needsReveal(mode: .set, hidden: false),
              PerformanceFormat.percent(50, hidden: true) == LedgerFormat.maskedAmount,
              LedgerFormat.spoken(PerformanceFormat.percent(-15, hidden: true)) == LedgerFormat.maskedAmountSpoken
        else { fatalError("screenCheck: hidden comparison and percentages") }
        let now = Prices.calendar.startOfDay(for: Date())
        let request = AssetPerformanceSection.HistoryRequest(now: now, ids: ["a"], retry: 0)
        guard request == AssetPerformanceSection.HistoryRequest(now: now.addingTimeInterval(60), ids: ["a"], retry: 0),
              request != AssetPerformanceSection.HistoryRequest(now: now, ids: ["b"], retry: 0),
              request != AssetPerformanceSection.HistoryRequest(now: now.addingTimeInterval(86_400), ids: ["a"], retry: 0),
              request != AssetPerformanceSection.HistoryRequest(now: now, ids: ["a"], retry: 1)
        else { fatalError("screenCheck: price request identity") }
        let old: [Holding] = [.coin(id: "bitcoin", quantity: 1), .coin(id: "ethereum", quantity: 2)]
        let more: [Holding] = [.coin(id: "bitcoin", quantity: 2), old[1]]
        let mixed: [Holding] = [.coin(id: "ethereum", quantity: 3)]
        var payment = CoinPayment()
        guard CoinChange(from: old, to: [old[1], old[0]]) == nil,
              CoinChange(from: old, to: more) == .increase,
              CoinChange(from: old, to: [old[0]]) == .decrease,
              CoinChange(from: old, to: mixed) == .mixed,
              payment.isValid, payment.moneyMoved(for: .increase) == nil else {
            fatalError("screenCheck: quantity change")
        }
        payment.text = "12.000"
        guard payment.moneyMoved(for: .increase) == 12_000, payment.moneyMoved(for: .decrease) == -12_000,
              payment.moneyMoved(for: .mixed) == 12_000, payment.moneyMoved(for: nil) == nil else {
            fatalError("screenCheck: coin payment")
        }
        payment.directionChanged(from: .increase, to: .decrease)
        guard payment.text.isEmpty else { fatalError("screenCheck: reversed payment") }
        payment.text = "12.000"
        payment.paid = false
        guard payment.text.isEmpty else { fatalError("screenCheck: reversed mixed payment") }
        payment.text = "12.000"
        guard payment.moneyMoved(for: .mixed) == -12_000 else { fatalError("screenCheck: coin proceeds") }
        payment.text = "12,5"
        guard !payment.isValid else { fatalError("screenCheck: fractional payment") }
    }

    @MainActor
    private static func checkScreen(in context: ModelContext) async {
        checkMovementInputs()
        let now = Date()
        let pngTime = "2026-12-26T03:00:00Z"
        guard let date = ScreenCapture.imageDate(original: nil, offset: nil, png: pngTime),
              ScreenCapture.imageDate(original: "2026:12:26 10:00:00", offset: "+07:00", png: nil) == date,
              ScreenCapture.imageDate(original: "2026:12:26 10:00:00", offset: "+07:00",
                                      png: "2026-12-25T03:00:00Z") == date,
              ScreenCapture.imageDate(original: nil, offset: nil, png: nil) == nil else {
            fatalError("screenCheck: capture time")
        }
        guard ScreenCapture.isRecent(now, now: now),
              ScreenCapture.isRecent(now.addingTimeInterval(-900), now: now),
              !ScreenCapture.isRecent(now.addingTimeInterval(-901), now: now),
              !ScreenCapture.isRecent(now.addingTimeInterval(1), now: now) else {
            fatalError("screenCheck: screenshot age")
        }
        func picture(_ width: CGFloat, _ height: CGFloat, _ lines: [(String, CGFloat, CGFloat, CGFloat)],
                     blueHeader: CGFloat = 0) -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            return UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { canvas in
                UIColor.white.setFill()
                canvas.fill(bounds)
                UIColor.systemBlue.setFill()
                canvas.fill(CGRect(x: 0, y: 0, width: width, height: blueHeader))
                for (text, x, y, size) in lines {
                    let font = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
                    let color = y < blueHeader ? UIColor.white : UIColor.black
                    (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
                }
            }
        }
        let calendar = LedgerFormat.calendar
        // Name every layout that fails, so one run on the Mac tells all of them.
        var wrong = [String]()
        let balance = await ScreenCapture.recognize(picture(921, 2000, [
            ("Trung Tâm Tài Chính", 240, 94, 40), ("Tài sản", 145, 210, 32), ("Phải trả", 585, 210, 32),
            ("Tổng tài sản hôm nay", 56, 310, 36), ("728.432đ", 56, 388, 68),
            ("So với 14/08/2026", 56, 510, 32), ("215.000đ", 416, 510, 32),
            ("Quỹ dã ngoại", 56, 704, 34), ("310.000đ", 610, 704, 34), ("Các tài sản còn lại", 56, 812, 34)
        ], blueHeader: 620))
        if balance.reading != .balance(amount: 728_432) { wrong.append("balance") }
        let summary = await ScreenCapture.recognize(picture(921, 2000, [
            ("Số dư khả dụng", 50, 280, 32), ("đ12.500.000", 46, 346, 56), ("Quét mã", 710, 364, 30),
            ("Tổng hạn mức 20.000.000 >", 50, 440, 30), ("Hóa đơn cần thanh toán", 60, 538, 28),
            ("đ1.250.000", 60, 588, 41), ("Thanh toán ngay", 566, 600, 28),
            ("ⓘ Ngày đến hạn 11 tháng 01 2027", 60, 660, 29),
            ("Còn 16 ngày nữa hóa đơn sẽ quá hạn", 122, 752, 29), ("Hạn mức lên đến 100tr", 80, 1280, 32)
        ]))
        if summary.reading != .debt(owed: 7_500_000, limit: 20_000_000, toPay: 1_250_000,
                                    due: Credit.date(forDay: 20270111, calendar: calendar)) { wrong.append("summary") }
        let columns = await ScreenCapture.recognize(picture(623, 1217, [
            ("Thẻ mẫu", 76, 212, 25), ("•••• ••••", 76, 250, 19),
            ("Số dư hiện tại", 76, 322, 17), ("VND 894,000", 76, 344, 18),
            ("Hạn mức khả dụng:", 76, 372, 15), ("VND 35,000,000", 76, 392, 15),
            ("Thanh toán đến hạn", 306, 322, 16), ("VND 0", 306, 344, 18), ("25 Dec 2026", 306, 372, 15),
            ("S", 567, 322, 17), ("5", 567, 344, 18), ("V", 567, 372, 15),
            ("Thanh toán", 142, 504, 16), ("Thanh toán bằng Điểm Thưởng", 308, 504, 15),
            ("7.500.000 VND", 76, 606, 18), ("700.000 VND", 306, 606, 18)
        ]))
        if columns.reading != .debt(owed: 894_000, limit: nil, toPay: 0,
                                    due: Credit.date(forDay: 20261225, calendar: calendar)) { wrong.append("columns") }
        let bank = BankSource.techcombank.profile.name
        let receipt = await ScreenCapture.recognize(picture(921, 2000, [
            ("11:05", 108, 52, 32), ("Giao dịch thành công", 27, 272, 40), ("Chia sẻ", 720, 280, 26),
            ("50.000", 30, 362, 72), ("đ", 380, 388, 40), ("Không tính vào chi tiêu", 84, 492, 28),
            ("11:05 - 26/12/2026 - Mã giao dịch: #100000000001 >", 26, 558, 28),
            ("Từ", 62, 668, 26), ("mo mo", 70, 730, 18), ("Nguyễn Văn A", 162, 722, 30),
            ("“NGUYEN VAN A chuyen tien qua MoMo”", 162, 778, 28),
            ("Tới", 62, 856, 27), ("NGUYEN VAN A", 162, 910, 30), ("\(bank) - 1900000000000", 162, 962, 28),
            ("Lưu người nhận để tìm lại nhanh hơn", 80, 1080, 28), ("Lưu", 766, 1080, 28)
        ]))
        let time = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 11, minute: 5))
        guard let time else { fatalError("screenCheck: date") }
        if receipt.reading != .payment(amount: 50_000, date: time, reference: "100000000001",
                                       receiver: "NGUYEN VAN A", bank: bank) { wrong.append("receipt") }
        let list = await ScreenCapture.recognize(picture(921, 2000, [
            ("Thông báo", 340, 100, 44),
            ("Ưu đãi", 60, 205, 32), ("Tương tác", 310, 205, 32), ("Tin doanh nghiệp", 580, 205, 32),
            ("Quan trọng", 50, 305, 36),
            ("Chuyển tiền • 1 phút trước", 140, 400, 32), ("•••", 820, 400, 30),
            ("Chuyển tiền thành công", 140, 465, 38),
            ("Bạn đã chuyển thành công số tiền", 140, 530, 34),
            ("20.000 đ đến MAU (Techcombank),", 140, 585, 34),
            ("số tài khoản ***1234.", 140, 640, 34),
            ("Nạp tiền • 17:05 24/12", 140, 775, 32), ("•••", 820, 775, 30),
            ("Nạp tiền thành công", 140, 840, 38),
            ("Quý Khách đã nạp thành công số tiền", 140, 905, 34),
            ("50.000 VND từ Ngân hàng Techcombank", 140, 960, 34),
            ("vào Ví MoMo.", 140, 1015, 34)
        ]), capturedAt: time)
        guard case .notices(let items)? = list.reading, case .notices? = list.cardIssue, items.count == 2,
              items[0].date == time.addingTimeInterval(-60), items[0].body.contains("20.000"),
              items[1].date == calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 17, minute: 5)),
              let input = items[1].input, case .parsed(let parsed) = BankParser.parse(input), parsed.amount == 50_000, wrong.isEmpty else {
            fatalError("screenCheck: wrong \(wrong), check notice list")
        }
        do {
            let key = EntryStore.stableID("receipt\n100000000001")
            let marker = "Mã giao dịch: #100000000001"
            let draft = EntryDraft(amount: 50_000, content: "Quầy mẫu", syncID: key)
            try EntryStore.save(draft, editing: nil, accepting: [], receiptMarker: marker, in: context)
            for repeatDraft in [draft, EntryDraft(amount: 50_000, content: "Quầy mẫu")] {
                do {
                    try EntryStore.save(repeatDraft, editing: nil, accepting: [], receiptMarker: marker, in: context)
                    fatalError("screenCheck: duplicate")
                } catch EntryError.duplicateReceipt {}
            }
            guard try context.fetchCount(FetchDescriptor<StoredNotice>()) == 1 else {
                fatalError("screenCheck: receipt count")
            }
            try checkPictureBalance(in: context)
            try checkPictureDebt(in: context)
            try checkDraftsAndPrices(in: context)
            FileHandle.standardError.write(Data("demo-ready\n".utf8))
        } catch {
            fatalError("screenCheck: receipt or wallet")
        }
    }

    @MainActor
    private static func checkPictureBalance(in context: ModelContext) throws {
        let cards = try EntryStore.cards(in: context)
        guard let cash = cards.first(where: { $0.role == .cash }),
              let bank = cards.first(where: { $0.isAutomatic }) else { throw AssetError.missing }
        let id = try AssetStore.add(name: "Ví thử", in: context)
        let taken = Date().addingTimeInterval(-120)
        let earlier = taken.addingTimeInterval(-60)
        try AssetStore.setAmount(210_000, id: id, asOf: earlier, fromMoMo: true, in: context)
        let choices = try EntryStore.cards(in: context)
        guard choices.filter({ $0.role == .cash }).map(\.id) == [cash.id]
        else { fatalError("screenCheck: moved role") }
        guard AssetStore.moMoTarget(opened: id, among: choices) == cash.id else { fatalError("screenCheck: wrong target") }
        do {
            try AssetStore.setHoldings([.gold(chi: 1)], id: cash.id, in: context)
            fatalError("screenCheck: converted receiving card")
        } catch AssetError.moMoCard {}
        try AssetStore.delete(id: cash.id, in: context)
        do {
            try AssetStore.setAmount(300_000, id: bank.id, asOf: earlier, fromMoMo: true, in: context)
            fatalError("screenCheck: bank accepted wallet total")
        } catch AssetError.moMoBank {}
        try AssetStore.setAmount(215_000, id: id, asOf: earlier, in: context)
        guard try !EntryStore.cards(in: context).contains(where: { $0.role == .cash })
        else { fatalError("screenCheck: ordinary picture claimed role") }
        try AssetStore.setAmount(220_000, id: id, asOf: earlier, fromMoMo: true, in: context)
        guard try EntryStore.cards(in: context).filter({ $0.role == .cash }).map(\.id) == [id]
        else { fatalError("screenCheck: missing role") }

        let wallet = try EntryStore.cards(in: context)
        func covered(_ date: Date, _ card: PersistentIdentifier) throws -> Bool {
            try !EntryStore.coveredCards(EntryDraft(date: date, card: .asset(card)), in: context).isEmpty
        }
        guard try EntryStore.wallet(.cash, in: context) == .asset(id), try covered(earlier, id),
              try covered(earlier.addingTimeInterval(-1), id), try !covered(taken, id),
              AssetStore.moMoTarget(opened: bank.id, among: wallet) == id
        else { fatalError("screenCheck: receipt boundary") }

        for (offset, amount) in [(-30.0, "18.000"), (30.0, "27.000")] {
            try NoticeStore.record(BankNotice(source: .momo, title: "Mây đã thanh toán dịch vụ bằng tiền Quỹ",
                                              subtitle: "", body: "Giao dịch thanh toán \(amount) ₫ bằng quỹ Sao thành công.",
                                              receivedAt: taken.addingTimeInterval(offset)), in: context)
        }
        let preview = try AssetStore.pictureBalance(325_000, id: id, asOf: taken, in: context)
        try AssetStore.setAmount(325_000, id: id, asOf: taken, in: context)
        guard preview.entryCount == 1, preview.amount == 298_000,
              try EntryStore.cards(in: context).first(where: { $0.id == id })?.amount == 298_000
        else { fatalError("screenCheck: wrong entries after capture") }
        try NoticeStore.record(BankNotice(source: .techcombank, title: "+ VND 12,000", subtitle: "",
                                          body: "Số dư: VND 312,000", receivedAt: taken), in: context)
        guard try !covered(taken.addingTimeInterval(1), id)
        else { fatalError("screenCheck: a later debit is not a balance reading") }
        let debit = EntryDraft(amount: 900, card: .asset(bank.id))
        try EntryStore.save(debit, editing: nil, accepting: [], in: context)
        for source in [BankSource.techcombank, .momo] {
            let target = source == .momo ? id : bank.id
            for offset in [-1.0, 0, 1] {
                let row = StoredNotice(BankNotice(source: source, title: "Mẫu", subtitle: "", body: "",
                                                  receivedAt: taken.addingTimeInterval(offset)))
                context.insert(row)
                try AfterSave.saveOnly(context)
                let draft = try EntryStore.draft(for: row.persistentModelID, in: context)
                guard draft.card == .asset(target), try covered(draft.date, target) == (offset <= 0)
                else { fatalError("screenCheck: unread notice balance boundary") }
            }
        }
        let paid = taken.addingTimeInterval(10)
        let picture = taken.addingTimeInterval(20)
        var receipt = EntryDraft(amount: 1_000, date: paid, card: .asset(id))
        guard try EntryStore.preview(receipt, editing: nil, receipt: true, in: context) == .remaining(297_000)
        else { fatalError("screenCheck: receipt preview") }
        let first = try EntryStore.save(receipt, editing: nil, accepting: [], receiptMarker: "Biên lai mẫu A", in: context)
        guard try EntryStore.cards(in: context).first(where: { $0.id == id })?.amount == 297_000
        else { fatalError("screenCheck: receipt debit") }
        receipt = EntryDraft(amount: 2_000, date: paid, card: .asset(id), targetCardID: bank.id)
        try EntryStore.save(receipt, editing: nil, accepting: [], receiptMarker: "Biên lai mẫu B", in: context)
        receipt = EntryDraft(amount: 4_000, date: paid, card: .asset(bank.id), targetCardID: id)
        try EntryStore.save(receipt, editing: nil, accepting: [], receiptMarker: "Biên lai mẫu C", in: context)
        try EntryStore.save(EntryDraft(amount: 500, date: paid, card: .asset(id)), editing: nil, accepting: [], in: context)
        let later = try AssetStore.pictureBalance(326_000, id: id, asOf: picture, in: context)
        try AssetStore.setAmount(326_000, id: id, asOf: picture, in: context)
        guard later.entryCount == 2, later.amount == 298_500,
              try EntryStore.cards(in: context).first(where: { $0.id == id })?.amount == later.amount
        else { fatalError("screenCheck: picture covers receipts but keeps later debit and manual entry") }
        // A corrected payment time moves the receipt to the other side of the picture, and back.
        for (date, amount) in [(taken.addingTimeInterval(25), Int64(297_500)), (paid, 298_500)] {
            var edit = try EntryStore.draft(for: first, in: context)
            edit.date = date
            try EntryStore.save(edit, editing: first, accepting: [], in: context)
            guard try EntryStore.cards(in: context).first(where: { $0.id == id })?.amount == amount
            else { fatalError("screenCheck: corrected receipt time") }
        }
        for target in [id, bank.id] {
            do {
                try AssetStore.setAmount(1, id: target, asOf: earlier, in: context)
                fatalError("screenCheck: older picture accepted")
            } catch AssetError.olderPicture {}
        }
    }

    @MainActor
    private static func checkPictureDebt(in context: ModelContext) throws {
        let taken = Date().addingTimeInterval(-120)
        var draft = CreditDraft(kind: .card, name: "Thẻ mẫu", amount: 120_000, remindersOn: false)
        let id = try CreditStore.save(draft, editing: nil, pictureAt: taken, in: context)
        guard try CreditStore.find(id, in: context).typedAt == taken else { fatalError("screenCheck: debt anchor") }
        do {
            try CreditStore.save(draft, editing: id, pictureAt: taken.addingTimeInterval(-1), in: context)
            fatalError("screenCheck: older debt accepted")
        } catch CreditError.olderPicture {}
        let move = CreditMoveDraft(creditID: id, transfer: .payDebt, amount: 13_000)
        _ = try CreditStore.record(move, accepting: [], in: context)
        draft = try CreditStore.draft(for: id, in: context)
        guard draft.amount == 107_000 else { fatalError("screenCheck: lost payment") }
        do {
            try CreditStore.save(draft, editing: id, pictureAt: taken.addingTimeInterval(1), in: context)
            fatalError("screenCheck: ignored payment")
        } catch CreditError.olderPicture {}
        // A lower debt read after paying must not reopen the cycle, with or without a stored bill.
        let day = LedgerFormat.calendar.component(.day, from: Date())
        for bill in [nil, Int64(90_000)] {
            var card = CreditDraft(kind: .card, name: "Thẻ đã trả", amount: 100_000, remindersOn: false)
            card.schedule = .monthly(dueDay: day, statementDay: nil)
            card.billed = bill
            let paid = try CreditStore.save(card, editing: nil, screenDue: bill == nil ? nil : Date(), in: context)
            try CreditStore.markSettled(id: paid, in: context)
            card = try CreditStore.draft(for: paid, in: context)
            card.amount = 30_000
            try CreditStore.save(card, editing: paid, pictureAt: Date(), in: context)
            let status = try CreditStore.find(paid, in: context).status(now: Date())
            guard status.state == .settled, status.owed == 30_000 else { fatalError("screenCheck: reopened paid cycle") }
            try CreditStore.markSettled(id: paid, undo: true, in: context)
            guard try CreditStore.newMove(for: paid, in: context).amount == 30_000 else { fatalError("screenCheck: undo paid mark") }
        }
        // Undoing the mark brings back the unpaid part of the bill, not purchases made after it closed.
        var plain = CreditDraft(kind: .card, name: "Thẻ trả dần", amount: 100_000, remindersOn: false)
        plain.schedule = .monthly(dueDay: day, statementDay: nil)
        let partly = try CreditStore.save(plain, editing: nil, in: context)
        _ = try CreditStore.record(CreditMoveDraft(creditID: partly, transfer: .payDebt, amount: 60_000), accepting: [], in: context)
        try CreditStore.markSettled(id: partly, in: context)
        plain = try CreditStore.draft(for: partly, in: context)
        plain.amount = 70_000
        try CreditStore.save(plain, editing: partly, pictureAt: Date(), in: context)
        try CreditStore.markSettled(id: partly, undo: true, in: context)
        guard try CreditStore.newMove(for: partly, in: context).amount == 40_000 else { fatalError("screenCheck: undo bill") }
        // A purchase older than the debt reading is already in it.
        let bought = try EntryStore.save(EntryDraft(amount: 5_000, date: Date().addingTimeInterval(-3600), card: .credit(partly)),
                                         editing: nil, accepting: [], receiptMarker: EntryStore.receiptPrefix + "1", in: context)
        guard try CreditStore.find(partly, in: context).status(now: Date()).owed == 70_000,
              try EntryStore.record(bought, in: context).credit != nil else { fatalError("screenCheck: receipt on card") }
        // The receipt still posts at its payment time after its note is cleared.
        var cleared = try EntryStore.draft(for: bought, in: context)
        cleared.content = ""
        try EntryStore.save(cleared, editing: bought, accepting: [], in: context)
        cleared = try EntryStore.draft(for: bought, in: context)
        cleared.date = Date()
        try EntryStore.save(cleared, editing: bought, accepting: [], in: context)
        guard try CreditStore.find(partly, in: context).status(now: Date()).owed == 75_000 else {
            fatalError("screenCheck: cleared receipt note")
        }
    }

    @MainActor
    private static func checkDraftsAndPrices(in context: ModelContext) throws {
        let cards = try EntryStore.cards(in: context)
        for source in [BankSource.techcombank, .momo] {
            let row = StoredNotice(BankNotice(source: source, title: "Mẫu", subtitle: "", body: "", receivedAt: Date()))
            context.insert(row)
            try AfterSave.saveOnly(context)
            guard let target = cards.first(where: { $0.role == source.profile.wallet }),
                  try EntryStore.draft(for: row.persistentModelID, in: context).card == .asset(target.id)
            else { fatalError("screenCheck: wrong source") }
        }
        // The demo seeds every quote. Remove one from this in-memory fixture.
        let quotes = try context.fetch(FetchDescriptor<StoredCoinPrice>())
        for quote in quotes where quote.coinID == "bitcoin" { context.delete(quote) }
        let asset = StoredAsset(name: "Ví thử giá", colorIndex: 0, sortOrder: 50)
        asset.holdingsData = try JSONEncoder().encode([Holding.coin(id: "bitcoin", quantity: 1)])
        context.insert(asset)
        try AfterSave.saveOnly(context)
        let store = PriceStore.shared
        let ids = try store.requestedCoinIDs(extraCoinIDs: ["ethereum", "unknown"], in: context)
        guard ids == ["bitcoin", "ethereum"], try AssetStore.load(in: context).contains(where: \.hasUnpricedHolding)
        else { fatalError("screenCheck: draft prices") }
        let unpriced = asset.holdingsData
        do {
            try AssetStore.setHoldings([], id: asset.persistentModelID, in: context)
            fatalError("screenCheck: unpriced exit accepted")
        } catch AssetError.missingPrice {}
        guard asset.holdingsData == unpriced, asset.updatedAt == nil, !context.hasChanges else {
            fatalError("screenCheck: unpriced exit changed the card")
        }
        let count = try context.fetchCount(FetchDescriptor<DailyTotal>())
        let past = Date().addingTimeInterval(-172_800)
        let day = Prices.calendar.startOfDay(for: past)
        DailyTotal.record(in: context, now: past)
        let closes = try context.fetch(FetchDescriptor<StoredAssetDay>(predicate: #Predicate { $0.day == day }))
        guard !closes.isEmpty, !closes.contains(where: { $0.assetKey == asset.syncKey }),
              try context.fetchCount(FetchDescriptor<DailyTotal>()) == count
        else { fatalError("screenCheck: incomplete history") }
    }

    @MainActor
    func makeContainer() throws -> ModelContainer {
        let schema = NoticeStore.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container: ModelContainer
        if self == .migrate {
            container = Self.migratedContainer()
        } else {
            container = try ModelContainer(for: schema, configurations: [config])
        }
        let context = container.mainContext
        context.autosaveEnabled = false
        try populatePrices(in: context)
        if self == .screenCheck {
            Task { await Self.checkScreen(in: context) }
            return container
        }
        if [.balancePage, .balancePick, .balanceCard].contains(self) {
            let now = Date()
            guard let cash = try EntryStore.cards(in: context).first(where: { $0.role == .cash })
            else { throw AssetError.missing }
            try AssetStore.setAmount(650_000, id: cash.id, asOf: now.addingTimeInterval(-600), in: context)
            try NoticeStore.record(BankNotice(source: .momo, title: "Mây đã thanh toán dịch vụ bằng tiền Quỹ",
                                              subtitle: "", body: "Giao dịch thanh toán 27.000 ₫ bằng quỹ Dã ngoại thành công.",
                                              receivedAt: now.addingTimeInterval(-60)), in: context)
            if self == .balanceCard { return container }
            var capture = ScreenCapture(reading: .balance(amount: 728_432), capturedAt: now.addingTimeInterval(-180))
            if self == .balancePick {
                let lines = ["Số dư khả dụng: 824.000đ", "Tiền gửi: 350.000đ", "Số dư cuối ngày: 799.000đ", "Phí: 0đ"]
                let page = lines.enumerated().map { index, text in
                    ScreenReading.Line(text: text, box: CGRect(x: 0.1, y: 0.2 + CGFloat(index) * 0.1, width: 0.8, height: 0.04))
                }
                capture = ScreenCapture(reading: nil, capturedAt: now, amounts: ScreenReading.amounts(page), recognizedLines: lines)
                guard capture.amounts.count == 4 else { fatalError("balancePick: missing choices") }
            }
            try QuickEntryRouter.shared.queue(capture)
            return container
        }
        if self == .screenNotices {
            let now = Date()
            let items: [ScreenReading.Notice] = [
                .init(title: "Chuyển tiền thành công",
                      body: "Bạn đã chuyển thành công số tiền 20.000 đ đến MAU (Techcombank), số tài khoản ***1234.",
                      date: now.addingTimeInterval(-60)),
                .init(title: "Nhận tiền chuyển khoản từ VND-TGTT-MAU",
                      body: "Số tiền 35.000 đ, kèm lời nhắn: \"Tiền ăn\".", date: now.addingTimeInterval(-300)),
                .init(title: "Thanh toán Quầy mẫu thành công",
                      body: "Bạn đã thực hiện thanh toán thành công cho Quầy mẫu với số tiền 25.000 đ. Nhấn để kiểm tra giao dịch ngay bạn nhé.",
                      date: now.addingTimeInterval(-3600)),
                .init(title: "Nạp tiền thành công",
                      body: "Quý Khách đã nạp thành công số tiền 50.000 đ từ Ngân hàng Techcombank vào Ví MoMo.",
                      date: now.addingTimeInterval(-7200)),
                .init(title: "Thông báo khác", body: "Mẫu chưa hỗ trợ.", date: now.addingTimeInterval(-86400))
            ]
            guard let saved = items[2].input else { throw SyncError.invalidRecord }
            try NoticeStore.record(saved, in: context)
            try QuickEntryRouter.shared.queue(ScreenCapture(reading: .notices(items)))
            return container
        }
        if [.screenA, .screenB, .screenUnknown, .screenCard].contains(self) {
            let card = CreditDraft(kind: .card, name: "Thẻ chi tiêu", amount: 2_300_000,
                                   schedule: .monthly(dueDay: 25, statementDay: nil),
                                   limit: self == .screenA ? 18_000_000 : nil, remindersOn: false)
            try CreditStore.save(card, editing: nil, in: context)
            if self == .screenCard { return container }
            let reading: ScreenReading?
            switch self {
            case .screenA:
                reading = .debt(owed: 7_500_000, limit: 20_000_000, toPay: 1_250_000,
                                due: Credit.date(forDay: 20270111, calendar: LedgerFormat.calendar))
            case .screenB:
                reading = .debt(owed: 894_000, limit: nil, toPay: 0,
                                due: Credit.date(forDay: 20261225, calendar: LedgerFormat.calendar))
            default:
                reading = nil
            }
            try QuickEntryRouter.shared.queue(ScreenCapture(reading: reading))
            return container
        }
        if try FeatureDemo.populate(self, in: context) { return container }
        guard self != .empty, self != .migrate else { return container }
        if self == .walletEmpty || self == .creditEmpty {
            _ = try AssetStore.load(in: context)
            return container
        }

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func add(_ daysAgo: Int, _ hour: Int, _ minute: Int, _ title: String,
                 _ balance: String, _ memo: String, source: BankSource = .techcombank) throws {
            guard let day = calendar.date(byAdding: .day, value: -daysAgo, to: today),
                  let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
            else { throw NoticeError.rawSave }
            let body = !source.profile.carriesBalance ? memo : "Tài khoản: 19000000001234\nSố dư: VND \(balance)\n\(memo)"
            let record = StoredNotice(BankNotice(source: source, title: title, subtitle: "",
                                                 body: body, receivedAt: date))
            context.insert(record)
            try AfterSave.saveOnly(context)
            try NoticeStore.process(record, in: context)
        }

        if Self.variant == .reportDay || Self.variant == .reportPast {
            let current = Ledger.month(of: today, calendar: calendar)
            let previous = Report.shift(current, by: -1, period: .month, calendar: calendar)
            let day = calendar.component(.day, from: today)
            let costs = [85_400, 240_000, 0, 125_000, 510_000, 0, 375_000, 92_000, 680_000]
            for month in [previous, current] {
                guard let offset = calendar.dateComponents([.day], from: month, to: today).day else {
                    throw NoticeError.rawSave
                }
                try add(offset, 7, 30, "+ VND 15000000", "15000000", "Lương tháng")
                let last = month == current ? day : offset - day + 1
                for number in 1...last {
                    var cost = costs[(number - 1) % costs.count]
                    if number == last - 3 { cost = 1_250_000 }
                    if number == last { cost = 331_000 }
                    guard cost > 0 else { continue }
                    try add(offset - number + 1, 10, 0, "- VND \(cost)", "9000000", "Chi sinh hoạt ngày \(number)")
                }
            }
            return container
        }

        if [DemoScreen.report, .reportQuarter, .reportYear, .sheetOff, .sheetOn].contains(self) {
            let start = Ledger.month(of: today, calendar: calendar)
            for offset in (0..<14).reversed() {
                guard let month = calendar.date(byAdding: .month, value: -offset, to: start),
                      let days = calendar.dateComponents([.day], from: month, to: today).day else { continue }
                let pay = 15_000_000 + (offset * 7 % 9) * 850_000
                try add(days, 7, 30, "+ VND \(pay)", "25000000", "Lương tháng")
                for (week, memo) in ["Tiền nhà", "Đi chợ", "Học phí", "Đi lại"].enumerated() where days >= week * 7 {
                    let cost = 1_250_000 + ((offset + week) * 5 % 7) * 425_000
                    try add(days - week * 7, 10, 0, "- VND \(cost)", "19000000", memo)
                }
                if days >= 14 {
                    try add(days - 14, 8, 15, "+ VND 2,500,000", "22000000", "Thưởng dự án")
                }
            }
        }

        let dayOfMonth = calendar.component(.day, from: today)
        try add(dayOfMonth + 7, 8, 30, "+ VND 5,000,000", "6,000,000", "Quỹ sinh hoạt")
        try add(7, 17, 20, "- VND 300,000", "5,700,000", "Mua sách")
        try add(5, 12, 15, "- VND 100,000", "5,600,000", "Cơm trưa")
        try add(3, 9, 10, "+ VND 500,000", "6,100,000", "Hoàn tiền đặt phòng")
        try add(2, 16, 30, "- VND 200,000", "5,900,000", "Vé xem phim")
        try add(1, 8, 15, "Biến động số dư", "5,900,000", "Thông báo giao dịch mẫu")
        try add(1, 18, 45, "- VND 400,000", "5,500,000", "Đi chợ cuối tuần")
        try add(0, 7, 10, "+ VND 2,000,000", "7,500,000", "Góp tiền nhà")
        for minute in [25, 28] {
            try add(0, 8, minute, "- VND 50,000", "7,450,000", "Cà phê sáng")
        }
        try add(0, 9, 5, "Thanh toán thành công", "", "Vé xe buýt 20.000 đ", source: .momo)
        if [DemoScreen.quickEntry, .quickCalc, .quickReview, .entrySaved, .detailManual, .reportCategory].contains(self) {
            try EntryDemo.populate(self, in: context)
        }
        if self == .categoryFilter {
            let now = Date()
            let monthStart = Ledger.month(of: now, calendar: calendar)
            let samples: [(TimeInterval, String, Int64, String)] = [
                (600, "an-uong", 85_000, "Cơm trưa"),
                (3_600, "an-uong", 45_000, "Cà phê sáng"),
                (7_200, "an-uong", 320_000, "Đi chợ"),
                (5_400, "di-lai", 120_000, "Đổ xăng")
            ]
            for (ago, categoryID, amount, memo) in samples {
                let date = max(monthStart, now.addingTimeInterval(-ago))
                let draft = EntryDraft(direction: .outgoing, amount: amount, categoryID: categoryID,
                                       content: memo, date: date)
                try EntryStore.save(draft, editing: nil, accepting: [], in: context)
            }
        }
        try add(0, 9, 35, "- VND 350,000", "7,100,000",
                "Mua rau củ, trái cây, bánh mì và nước uống cho buổi dã ngoại cuối tuần cùng gia đình tại công viên")
        if [DemoScreen.wallet, .entry, .manyAssets, .cardOpen, .goldEntry, .coinEntry, .goldHistory, .goldRing, .quickCalc, .move,
            .creditDebts, .creditLent, .creditForm, .creditDetail, .creditPay, .installment, .creditEmpty,
            .settings, .backup, .backupRestore, .lock, .walletHidden, .creditHidden].contains(self) {
            try populateAssets(in: context)
        }
        if [DemoScreen.creditDebts, .creditLent, .creditForm, .creditDetail, .creditPay, .installment,
            .creditHidden].contains(self) {
            try populateCredits(in: context, today: today, calendar: calendar)
        }
        if self == .goldTrades || self == .goldTradeForm || self == .cardOpenGold {
            try populateAssets(in: context)
            func trade(_ days: Int, _ kind: GoldKind, _ chi: Decimal, _ price: Int64, buy: Bool = true) throws {
                let date = Prices.calendar.startOfDay(for: Date()).addingTimeInterval(-Double(days) * 86_400)
                let draft = GoldTradeDraft(isBuy: buy, kind: kind, chi: chi, pricePerChi: price,
                                           date: date, note: days == 89 ? "Vàng đã có" : "")
                try GoldTradeStore.save(draft, editing: nil, in: context)
            }
            try trade(89, .sjc, 5, 11_800_000)
            try trade(30, .ring, Decimal(25) / 10, 12_800_000)
            try trade(15, .sjc, 2, 12_500_000)
            try trade(3, .sjc, 2, 12_900_000, buy: false)
        }
        if [DemoScreen.wallet, .walletHidden, .cardOpen, .cardOpenGold, .coinEntry].contains(self) {
            try populateHistory(in: context)
        }
        return container
    }

    @MainActor
    private func populateHistory(in context: ModelContext) throws {
        let today = Prices.calendar.startOfDay(for: Date())
        func day(_ age: Int) -> Date { today.addingTimeInterval(-Double(age) * 86_400) }
        let cards = try context.fetch(FetchDescriptor<StoredAsset>())
        for card in cards where !card.usesGoldTrades {
            guard let key = card.syncKey else { throw AssetError.missing }
            let fund = card.name == "Quỹ mở"
            let coins = try card.holdings().coinIDs
            guard fund || !coins.isEmpty || card.name == "Tiết kiệm" || card.role == .cash else { continue }
            if fund || !coins.isEmpty {
                context.insert(StoredAssetFlow(key: StoredAssetFlow.openingKey(key), assetKey: key, date: day(89),
                                               amount: fund ? 32_000_000 : coins.count == 1 ? 17_000_000 : 25_500_000,
                                               isOpening: true, isPurchase: !coins.isEmpty))
            }
            if fund { context.insert(StoredAssetFlow(assetKey: key, date: day(41), amount: 5_000_000)) }
            let holdings = try card.holdings()
            for age in 1..<90 {
                let wave = sin(Double(age) / 6) + 0.35 * sin(Double(age) / 2)
                let value: Int64
                if fund {
                    let growth = Int64(age) * 33_000 - Int64(wave * 610_000)
                    value = card.amount - growth - (age > 41 ? 5_000_000 : 0)
                } else if !coins.isEmpty {
                    var quotes = [String: CoinPrice]()
                    for id in coins {
                        let base: Int64 = id == "bitcoin" ? 1_250_000_000 : 50_000_000
                        let price = Decimal(base) * Decimal(1000 - age * 2 + Int(wave * 60)) / 1000
                        context.insert(StoredCoinDay(id: id, quote: CoinDay(day: day(age), vnd: price)))
                        quotes[id] = CoinPrice(vnd: price, date: day(age))
                    }
                    guard let amount = Prices.value(of: holdings, gold: [:], coins: quotes, now: day(age)).amount
                    else { throw AssetError.save }
                    value = amount
                } else if card.role == .cash {
                    value = card.amount + Int64(age % 14) * 175_000 + Int64(wave * 280_000)
                } else {
                    value = card.amount - Int64(age) * 18_000
                }
                context.insert(StoredAssetDay(assetKey: key, day: day(age), value: value, readAt: day(age), holdingsData: card.holdingsData))
            }
        }
        try AfterSave.saveOnly(context)
    }

    @MainActor
    private func populatePrices(in context: ModelContext) throws {
        let now = Date()
        let calendar = Prices.calendar
        let today = calendar.startOfDay(for: now)
        for kind in GoldKind.allCases {
            let base: Int64 = kind == .sjc ? 130_000_000 : 126_500_000
            for age in 0..<90 {
                guard let day = calendar.date(byAdding: .day, value: -age, to: today) else { throw AssetError.save }
                let wave = sin(Double(age) / 5) * 24 + sin(Double(age) / 2) * 8
                let buy = base + (Int64(wave) - Int64(age)) * 100_000
                let quote = GoldDay(day: day, buy: buy, sell: buy + 3_000_000)
                context.insert(StoredGoldDay(kind: kind, quote: quote))
            }
        }
        let invented: [String: Decimal] = ["bitcoin": 1_250_000_000, "ethereum": 50_000_000, "tether": 26_000]
        for (index, coin) in Coins.all.enumerated() {
            let price = invented[coin.id] ?? Decimal(100_000 + index * 5_000)
            context.insert(StoredCoinPrice(id: coin.id, quote: CoinPrice(vnd: price, date: now)))
        }
        try AfterSave.saveOnly(context)
    }

    @MainActor
    private func populateAssets(in context: ModelContext) throws {
        let amounts: [String: Int64] = [
            "Tiết kiệm": 150_000_000, "Chứng khoán": 118_500_000, "Vàng": 96_000_000,
            BankSource.momo.profile.walletName: 12_000_000, "Quỹ mở": 40_000_000, "Crypto": 20_000_000
        ]
        let showHoldings = [DemoScreen.wallet, .walletHidden, .cardOpen, .cardOpenGold, .goldEntry,
                            .coinEntry, .goldHistory, .goldRing].contains(self)
        for asset in try AssetStore.load(in: context) where !asset.isAutomatic {
            guard let amount = amounts[asset.name] else { throw AssetError.missing }
            if showHoldings, asset.name == "Vàng" {
                try AssetStore.setHoldings([.gold(chi: Decimal(75) / 10)], id: asset.id, in: context)
            } else if showHoldings, asset.name == "Crypto" {
                let holdings: [Holding] = self == .coinEntry
                    ? [.coin(id: "bitcoin", quantity: Decimal(2) / 100),
                       .coin(id: "ethereum", quantity: Decimal(1) / 10)]
                    : [.coin(id: "bitcoin", quantity: Decimal(16) / 1000)]
                try AssetStore.setHoldings(holdings, id: asset.id, in: context)
            } else {
                try AssetStore.setAmount(amount, id: asset.id, in: context)
            }
        }
        guard self == .manyAssets else { return }
        let extras: [(String, Int64)] = [
            ("Nhà đất", 98_765_432_100), ("Góp vốn mở quán cà phê cùng bạn", 250_000_000),
            ("Trái phiếu", 80_000_000), ("Tiền lẻ", 250_000)
        ]
        for (name, amount) in extras {
            let id = try AssetStore.add(name: name, in: context)
            try AssetStore.setAmount(amount, id: id, in: context)
        }
    }

    @MainActor
    private func populateCredits(in context: ModelContext, today: Date, calendar: Calendar) throws {
        let twoDaysAgo = calendar.date(byAdding: .day, value: -2, to: today) ?? today
        let threeDaysLater = calendar.date(byAdding: .day, value: 3, to: today) ?? today
        let fiveDaysLater = calendar.date(byAdding: .day, value: 5, to: today) ?? today
        let tenDaysLater = calendar.date(byAdding: .day, value: 10, to: today) ?? today

        let dueDayCard = calendar.component(.day, from: threeDaysLater)
        let dueDayPlan = calendar.component(.day, from: fiveDaysLater)
        let dueDaySettled = calendar.component(.day, from: tenDaysLater)

        // 1. Overdue loan (single due date 2 days ago)
        var overdueLoan = CreditDraft(kind: .loan)
        overdueLoan.name = "Vay anh Khánh"
        overdueLoan.amount = 3_000_000
        overdueLoan.schedule = .once(twoDaysAgo)
        overdueLoan.note = "Mượn tạm đóng tiền bảo hiểm"
        try CreditStore.save(overdueLoan, editing: nil, in: context)

        // 2. Credit card with limit, upcoming in 3 days
        var cardDraft = CreditDraft(kind: .card)
        cardDraft.name = "Thẻ Sao Mai"
        cardDraft.amount = 4_800_000
        cardDraft.limit = 20_000_000
        cardDraft.schedule = .monthly(dueDay: dueDayCard, statementDay: nil)
        cardDraft.note = "Thẻ chi tiêu hằng tháng"
        let cardID = try CreditStore.save(cardDraft, editing: nil, in: context)

        // 3. Installment plan loan (3/12 kỳ, upcoming in 5 days)
        let plan = InstallmentPlan(
            price: 18_000_000,
            cashPrice: 17_200_000,
            downPayment: 3_000_000,
            months: 12,
            monthlyRate: Decimal(8) / 10,
            method: .flat,
            upfrontFee: .percent(2),
            monthlyFee: 12_000
        )
        var planDraft = CreditDraft(kind: .loan)
        planDraft.name = "Trả góp Laptop"
        planDraft.plan = plan
        planDraft.paidPeriods = 3
        if case .success(let res) = plan.result() {
            planDraft.amount = res.open(afterPaid: 3)
            planDraft.installment = res.monthlyPayment
        }
        planDraft.schedule = .monthly(dueDay: dueDayPlan, statementDay: nil)
        planDraft.paymentsAreSpending = true
        planDraft.spendingCategoryID = "mua-sam"
        planDraft.note = "Trả góp 12 tháng tại cửa hàng"
        let planID = try CreditStore.save(planDraft, editing: nil, in: context)

        // Record a sample payment movement so creditDetail has visible history
        var sampleMove = try CreditStore.newMove(for: planID, in: context)
        sampleMove.transfer = .payDebt
        sampleMove.amount = 500_000
        sampleMove.card = .none
        sampleMove.date = Date().addingTimeInterval(-3_600)
        sampleMove.note = "Trả trước một phần kỳ 4"
        try CreditStore.record(sampleMove, accepting: [], in: context)

        var cardMove = try CreditStore.newMove(for: cardID, in: context)
        cardMove.transfer = .payDebt
        cardMove.amount = 800_000
        cardMove.card = .none
        cardMove.date = Date().addingTimeInterval(-7_200)
        cardMove.note = "Thanh toán một phần sao kê"
        try CreditStore.record(cardMove, accepting: [], in: context)

        // 4. Settled pay-later wallet
        var settledCard = CreditDraft(kind: .card)
        settledCard.name = "Ví Trả Sau Xanh"
        settledCard.amount = 1_200_000
        settledCard.limit = 10_000_000
        settledCard.schedule = .monthly(dueDay: dueDaySettled, statementDay: nil)
        let settledCardID = try CreditStore.save(settledCard, editing: nil, in: context)
        try CreditStore.markSettled(id: settledCardID, in: context)

        // 5. Done loan (appears in collapsed "Đã xong")
        var doneLoan = CreditDraft(kind: .loan)
        doneLoan.name = "Vay sửa bếp"
        doneLoan.amount = 0
        doneLoan.schedule = .none
        doneLoan.remindersOn = false
        try CreditStore.save(doneLoan, editing: nil, in: context)

        // 6. Lent item with due date in 3 days
        var lentMinh = CreditDraft(kind: .lent)
        lentMinh.name = "Minh"
        lentMinh.amount = 5_000_000
        lentMinh.schedule = .once(threeDaysLater)
        lentMinh.note = "Ứng tiền đi công tác"
        try CreditStore.save(lentMinh, editing: nil, in: context)

        // 7. Lent item without due date
        var lentLan = CreditDraft(kind: .lent)
        lentLan.name = "Lan"
        lentLan.amount = 2_000_000
        lentLan.schedule = .none
        lentLan.remindersOn = false
        lentLan.note = "Góp tiền đặt vé"
        try CreditStore.save(lentLan, editing: nil, in: context)

        // 8. Done lent item
        var doneLent = CreditDraft(kind: .lent)
        doneLent.name = "Hùng"
        doneLent.amount = 0
        doneLent.schedule = .none
        doneLent.remindersOn = false
        try CreditStore.save(doneLent, editing: nil, in: context)
    }

    @MainActor
    private static func migratedContainer() -> ModelContainer {
        do {
            try BeforeCredits.checkMigration()
            try Legacy14.checkMigration()
            try checkMoney()
            try EntryDemo.checkCardHistory()
            _ = try migrate(from: .v11)
            _ = try migrate(from: .v12)
            return try migrate(from: .v13)
        } catch {
            fatalError("Migration check failed: \(error)")
        }
    }

    @MainActor
    private static func checkMoney() throws {
        let schema = NoticeStore.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = container.mainContext
        context.autosaveEnabled = false
        let cards = try EntryStore.cards(in: context)
        guard let bank = cards.first(where: { $0.isAutomatic }), let cash = cards.first(where: { $0.role == nil })
        else { fatalError("Missing test wallets") }

        func capture(_ title: String, _ body: String, at date: Date = Date()) throws -> StoredNotice {
            let row = StoredNotice(BankNotice(source: .techcombank, title: title, subtitle: "", body: body, receivedAt: date))
            context.insert(row)
            try AfterSave.saveOnly(context)
            try NoticeStore.process(row, in: context)
            return row
        }
        func balance() throws -> Int64? {
            try EntryStore.cards(in: context).first(where: { $0.id == bank.id })?.amount
        }
        for direction in [Direction.outgoing, .incoming] {
            let outgoing = direction == .outgoing
            let title = outgoing ? "- VND 100,000" : "+ VND 100,000"
            try AssetStore.setAmount(outgoing ? 1_000_000 : 800_000, id: bank.id, in: context)
            let notice = try capture(title, "Số dư: VND 900,000")
            var draft = EntryDraft(direction: direction, amount: 100_000, categoryID: outgoing ? "di-lai" : nil,
                                   card: .asset(bank.id))
            let warnings = try EntryStore.warnings(for: draft, editing: nil, in: context)
            guard try EntryStore.preview(draft, editing: nil, in: context) == .remaining(900_000)
            else { fatalError("Preview charged a repeat") }
            let id = try EntryStore.save(draft, editing: nil, accepting: warnings, in: context)
            guard notice.matchesEntry, try balance() == 900_000 else { fatalError("Double wallet posting") }
            draft.amount = 50_000
            guard try EntryStore.preview(draft, editing: id, in: context) == .remaining(outgoing ? 850_000 : 950_000)
            else { fatalError("Xem trước chưa bỏ đối chiếu số tiền cũ") }
            try EntryStore.save(draft, editing: id, accepting: [], in: context)
            guard !notice.matchesEntry, try balance() == (outgoing ? 850_000 : 950_000)
            else { fatalError("Edit did not release match") }
            draft.amount = 100_000
            try EntryStore.save(draft, editing: id, accepting: warnings, in: context)
            try EntryStore.countDuplicate(id: notice.persistentModelID, in: context)
            guard try balance() == (outgoing ? 800_000 : 1_000_000) else { fatalError("Separate posting lost") }
            try EntryStore.countDuplicate(id: notice.persistentModelID, counted: false, in: context)
            guard !notice.countedByUser, notice.possibleDuplicate, try balance() == 900_000
            else { fatalError("Undoing a separate posting did not restore the balance") }
            try EntryStore.countDuplicate(id: notice.persistentModelID, in: context)
            try NoticeStore.delete(notice, in: context)
            guard try balance() == 900_000 else { fatalError("Lost wallet fallback") }
            let later = try capture(title, "Số dư: VND 900,000")
            guard later.matchesEntry, try balance() == 900_000 else { fatalError("Late bank posting") }
            try NoticeStore.delete(EntryStore.record(id, in: context), in: context)
            guard !later.matchesEntry, later.categoryID == draft.categoryID, try balance() == 900_000
            else { fatalError("Lost bank reading or category") }
            try NoticeStore.delete(later, in: context)
        }

        try AssetStore.setAmount(1_000_000, id: bank.id, in: context)
        let received = Date()
        let debt = try CreditStore.save(CreditDraft(kind: .loan, name: "Xe", amount: 500_000), editing: nil, in: context)
        let move = CreditMoveDraft(creditID: debt, transfer: .payDebt, amount: 100_000, card: .asset(bank.id))
        let payment = try CreditStore.record(move, accepting: [], in: context)
        // A delayed notice can predate the typed balance even though the payment came after it.
        let unlinked = try capture("- VND 100,000", "Số dư: VND 900,000", at: received)
        let typed = try EntryStore.record(payment, in: context)
        let linked = typed.creditAt
        guard unlinked.matchesEntry, unlinked.credit == nil, try balance() == 900_000,
              try CreditStore.draft(for: debt, in: context).amount == 400_000
        else { fatalError("Payment did not match the delayed notice") }
        try NoticeStore.delete(typed, in: context)
        guard !unlinked.possibleDuplicate, unlinked.credit?.persistentModelID == debt, unlinked.creditAt == linked,
              unlinked.transferKind == Transfer.payDebt.rawValue, try balance() == 900_000,
              try CreditStore.draft(for: debt, in: context).amount == 400_000,
              try AssetStore.monthSummary(now: Date(), calendar: LedgerFormat.calendar, in: context).outgoing == 0
        else { fatalError("Deleting a matched payment changed debt, wallet or spending") }
        try NoticeStore.delete(unlinked, in: context)
        try CreditStore.delete(id: debt, in: context)

        try AssetStore.setAmount(500, id: cash.id, in: context)
        let id = try EntryStore.save(EntryDraft(amount: 100, card: .asset(cash.id)), editing: nil, accepting: [], in: context)
        try AssetStore.setHoldings([.gold(chi: 1)], id: cash.id, in: context)
        var memo = try EntryStore.draft(for: id, in: context)
        memo.content = "Đã sửa"
        try EntryStore.save(memo, editing: id, accepting: [], in: context)
        let edited = try EntryStore.record(id, in: context)
        guard edited.card?.persistentModelID == cash.id, edited.cardDelta == -100 else { fatalError("Wallet detached") }
        try AssetStore.setHoldings([], id: cash.id, in: context)

        let card = try CreditStore.save(CreditDraft(kind: .card, name: "Thẻ", amount: 0), editing: nil, in: context)
        let purchase = EntryDraft(amount: 100_000, card: .credit(card))
        let buy = try EntryStore.save(purchase, editing: nil, accepting: [], in: context)
        let first = try capture("- VND 100,000", "Số dư: VND 800,000")
        try CreditStore.link(notice: first.persistentModelID, to: card, in: context)
        let copy = try capture("- VND 100,000", "Số dư: VND 800,000")
        guard !first.matchesEntry, copy.possibleDuplicate,
              try EntryStore.warnings(for: purchase, editing: nil, in: context).isEmpty,
              try CreditStore.draft(for: card, in: context).amount == 0 else { fatalError("Purchase hid repayment") }
        try NoticeStore.delete(first, in: context)
        guard copy.credit?.persistentModelID == card, copy.transferKind == Transfer.payDebt.rawValue,
              try CreditStore.draft(for: card, in: context).amount == 0 else { fatalError("Lost promoted repayment") }
        let row = try EntryStore.record(buy, in: context)
        let undo = NoticeSnapshot(row)
        let second = try CreditStore.save(CreditDraft(kind: .card, name: "Thẻ khác", amount: 0), editing: nil, in: context)
        var moved = purchase
        moved.card = .credit(second)
        try EntryStore.save(moved, editing: buy, accepting: [], in: context)
        guard !undo.isSameEntry(as: NoticeSnapshot(row)) else { fatalError("Undo ignored credit change") }
        var renamed = try CreditStore.draft(for: card, in: context)
        renamed.name = "Thẻ đã đổi tên"
        try CreditStore.save(renamed, editing: card, in: context)
        let totals = try CreditStore.totals(in: context)
        guard renamed.amount == -100_000, totals.debts == 100_000, totals.net == totals.assets
        else { fatalError("Overpaid credit lost") }

        let repeatNotice = try capture("- VND 600", "Giao dịch cho vay")
        let day = LedgerFormat.calendar.component(.day, from: Date())
        let lent = CreditDraft(kind: .lent, name: "Minh", amount: 600, schedule: .monthly(dueDay: day, statementDay: nil),
                               installment: 100, remindersOn: false, openingCard: .asset(cash.id))
        guard let entry = lent.openingEntry else { fatalError("Missing opening") }
        let warnings = try EntryStore.warnings(for: entry, editing: nil, in: context)
        let loan = try CreditStore.save(lent, editing: nil, accepting: warnings, in: context)
        let stored = try CreditStore.find(loan, in: context)
        guard warnings.count == 2, repeatNotice.matchesEntry, stored.installment == 100,
              stored.status(now: Date()).state == .toPay(amount: 100, daysLeft: 0)
        else { fatalError("Opening installment missing") }
        try checkPlan(card: card, bank: bank.id, in: context)
    }

    @MainActor
    private static func checkPlan(card: PersistentIdentifier, bank: PersistentIdentifier, in context: ModelContext) throws {
        let calendar = LedgerFormat.calendar
        guard let first = calendar.date(from: DateComponents(year: 2099, month: 1, day: 31))
        else { fatalError("Invalid first due date") }
        guard CreditFormat.owedText(.min).contains(Int64.min.magnitude.formatted(.number.locale(LedgerFormat.locale)))
        else { fatalError("Incorrect overpayment magnitude") }
        let rate = Decimal(1124) / 1000
        guard CreditFormat.parseDecimal(CreditFormat.editableDecimal(rate)) == rate else { fatalError("Rounded rate") }
        func plan(_ fee: Int64) -> InstallmentPlan {
            InstallmentPlan(price: 1_200_000, cashPrice: 1_200_000, downPayment: 0, months: 6, monthlyRate: rate,
                            method: .flat, upfrontFee: .percent(rate), monthlyFee: fee)
        }
        let draft = CreditDraft(kind: .loan, name: "Máy", schedule: .once(first), plan: plan(0), remindersOn: false)
        let id = try CreditStore.save(draft, editing: nil, in: context)
        let stored = try CreditStore.find(id, in: context)
        let typedAt = stored.typedAt
        let move = CreditMoveDraft(creditID: id, transfer: .payDebt, amount: 100_000, card: .asset(bank))
        // The notice of the same amount repaid the card, not this loan.
        guard try CreditStore.warnings(for: move, in: context).isEmpty,
              try CreditStore.preview(for: move, in: context) == .remaining(700_000)
        else { fatalError("Unrelated repayment affected loan preview") }
        let payment = try CreditStore.record(move, accepting: [], in: context)
        guard try CreditStore.draft(for: card, in: context).amount == -100_000,
              try EntryStore.cards(in: context).first(where: { $0.id == bank })?.amount == 700_000
        else { fatalError("Loan payment hid a card repayment") }
        var edit = try CreditStore.draft(for: id, in: context)
        let original = try plan(0).result().get().open(afterPaid: 0)
        guard edit.firstDue == first, edit.plan == plan(0), edit.amount == original - 100_000,
              stored.status(now: Date()).state == .notYet else { fatalError("Plan did not round trip") }
        edit.name = "Máy mới"
        try CreditStore.save(edit, editing: id, in: context)
        guard stored.typedAt == typedAt, stored.status(now: Date()).owed == original - 100_000
        else { fatalError("Rename retyped debt") }
        edit.plan = plan(10_000)
        try CreditStore.save(edit, editing: id, in: context)
        guard stored.status(now: Date()).owed == original - 40_000 else { fatalError("Lost partial payment") }
        try NoticeStore.delete(EntryStore.record(payment, in: context), in: context)
        guard stored.status(now: Date()).owed == original + 60_000 else { fatalError("Payment no longer live") }
        edit.paidPeriods = 6
        try CreditStore.save(edit, editing: id, in: context)
        var closed = try CreditStore.draft(for: id, in: context)
        closed.name = "Máy đã trả hết"
        try CreditStore.save(closed, editing: id, in: context)
        guard closed.paidPeriods == 6, stored.status(now: Date()).owed == 0 else { fatalError("Reopened plan") }
    }

    private enum Release { case v11, v12, v13 }

    @MainActor
    private static func migrate(from version: Release) throws -> ModelContainer {
        let folder = try BackupArchive.temporaryDirectory()
        let url = folder.appendingPathComponent("notices.store")
        let input = BankNotice(source: .techcombank, title: "+ VND 5,000", subtitle: "",
                               body: "Số dư: VND 15,000\nGiao dịch mẫu", receivedAt: Date())

        // 1.2 and 1.3 share the same frozen asset schema.
        try autoreleasepool {
            let schema: Schema
            switch version {
            case .v11: schema = Schema([Legacy.StoredNotice.self])
            case .v12: schema = Schema([Legacy.StoredNotice.self, Legacy.StoredAsset.self])
            case .v13: schema = Schema([Legacy13.StoredNotice.self, Legacy.StoredAsset.self,
                                        Legacy13.PendingSheetDeletion.self])
            }
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let legacy = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(legacy)
            if version == .v13 {
                context.insert(Legacy13.StoredNotice(input))
                context.insert(Legacy13.PendingSheetDeletion())
            } else {
                context.insert(Legacy.StoredNotice(input))
                if version == .v12 {
                    let bank = Legacy.StoredAsset()
                    bank.name = "Techcombank"
                    bank.isAutomatic = true
                    bank.amount = 0
                    bank.updatedAt = nil
                    bank.sortOrder = 0
                    context.insert(bank)
                    // The repeat at minute 27 was deleted in 1.2, leaving a gap before minute 36.
                    for delay in [540.0, 1080.0, 2160.0] {
                        let copy = Legacy.StoredNotice(input)
                        copy.receivedAt = input.receivedAt.addingTimeInterval(delay)
                        copy.possibleDuplicate = true
                        context.insert(copy)
                    }
                }
            }
            if version != .v11 { context.insert(Legacy.StoredAsset()) }
            try AfterSave.saveOnly(context)
        }

        let container = try NoticeStore.openStore(at: url)
        let context = container.mainContext
        let notices = try context.fetch(FetchDescriptor<StoredNotice>(sortBy: [SortDescriptor(\.receivedAt)]))
        let deletions = try context.fetch(FetchDescriptor<PendingSheetDeletion>())
        guard deletions.map(\.syncID) == (version == .v13 ? ["deleted"] : []) else {
            fatalError("Migration lost pending Sheet deletions")
        }
        guard notices.count == (version == .v12 ? 4 : 1), let row = notices.first, row.syncID != nil,
              version != .v13 || row.syncID == "saved",
              row.body == input.body, row.title == input.title, row.processed,
              row.credit == nil, row.creditAt == nil, row.transferKind == nil,
              !row.isManual, row.categoryID == nil, row.card == nil, row.cardDelta == 0,
              !row.matchesEntry, !row.countedByUser, !row.possibleDuplicate, row.repeatGroup != nil,
              row.amount == 5_000, row.balance == 15_000, row.memo == "Giao dịch mẫu" else {
            fatalError("Migration lost the saved notice")
        }
        for copy in notices.dropFirst() {
            guard copy.repeatGroup == row.repeatGroup, copy.possibleDuplicate, !copy.matchesEntry
            else { fatalError("Migration lost the legacy repeat group") }
            try NoticeStore.delete(copy, in: context)
        }
        let assets = try AssetStore.load(in: context)
        if version != .v11 {
            guard assets.count == (version == .v12 ? 2 : 1),
                  assets.first?.name == "Tiết kiệm", assets.first?.amount == 42_000,
                  assets.first?.updatedAt != nil, assets.first?.holdings.isEmpty == true,
                  assets.first?.priceDate == nil else { fatalError("Migration lost the saved asset") }
        } else if assets.count != 7 {
            fatalError("Migration failed to seed the 1.1 wallet")
        }
        if version != .v13, assets.first(where: { $0.isAutomatic })?.amount != 15_000 {
            fatalError("Migration lost the Techcombank balance")
        }
        if version == .v11 {
            // EntryDemo exercises holdings on the first manual wallet. Give an ordinary card a balance.
            guard let manual = assets.first(where: { $0.role == nil }),
                  let receiver = assets.first(where: { $0.role == .cash }) else { throw AssetError.missing }
            try AssetStore.setAmount(1, id: manual.id, in: context)
            let choices = try EntryStore.cards(in: context)
            guard choices.first(where: { !$0.isAutomatic })?.id == manual.id,
                  AssetStore.moMoTarget(opened: manual.id, among: choices) == receiver.id
            else { fatalError("Migration changed the receiving wallet") }
        }
        try EntryDemo.checkMigration(in: context, backupFixture: version == .v13 ? url : nil)
        return container
    }
}

extension EntryDemo {
    static func checkCardHistory() throws {
        let schema = NoticeStore.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let context = ModelContext(container)
        let calendar = LedgerFormat.vietnamCalendar
        let now = Date()
        let start = Ledger.month(of: now, calendar: calendar)
        let bank = StoredAsset(name: "Bank", isAutomatic: true, colorIndex: 0, sortOrder: 0)
        let cash = StoredAsset(name: "Cash", colorIndex: 1, sortOrder: 1)
        let credit = StoredCredit(kind: .card, name: "Credit", colorIndex: 2, now: now)
        context.insert(bank)
        context.insert(cash)
        context.insert(credit)

        let input = BankNotice(source: .techcombank, title: "", subtitle: "", body: "", receivedAt: start)
        let manual = StoredNotice(manualAt: start)
        let repeatRow = StoredNotice(input)
        let review = StoredNotice(input)
        let payment = StoredNotice(input)
        let purchase = StoredNotice(input)
        for row in [manual, repeatRow, review, payment, purchase] {
            context.insert(row)
            row.amount = 50
            row.direction = Direction.outgoing.rawValue
            row.processed = true
        }
        manual.card = bank
        repeatRow.possibleDuplicate = true
        repeatRow.matchesEntry = true
        review.reviewReason = "Check"
        review.receivedAt = start.addingTimeInterval(1)
        payment.card = bank
        payment.credit = credit
        payment.transferKind = Transfer.payDebt.rawValue
        purchase.isManual = true
        purchase.credit = credit
        for _ in 0..<101 {
            let row = StoredNotice(manualAt: start.addingTimeInterval(-1))
            context.insert(row)
            row.card = cash
        }
        let older = StoredNotice(manualAt: start.addingTimeInterval(-2))
        context.insert(older)
        older.card = bank
        try context.save()

        let first = try CardHistory.load(bank.persistentModelID, limit: 1, now: now, calendar: calendar, in: context)
        let all = try CardHistory.load(bank.persistentModelID, limit: 5, now: now, calendar: calendar, in: context)
        guard first.entries.count == 1, first.entries.first === review, first.hasMore,
              first.month == all.month, first.month.outgoing == 50,
              first.month.reviewCount == 1, first.month.duplicateCount == 1,
              all.entries.count == 5, all.entries.last === older, !all.hasMore,
              all.entries.contains(where: { $0 === manual }),
              all.entries.contains(where: { $0 === repeatRow && $0.possibleDuplicate }),
              let linked = all.entries.first(where: { $0 === payment }),
              NoticeSnapshot(linked).creditName == "Credit", NoticeSnapshot(linked).transfer == .payDebt
        else { fatalError("Wrong automatic card history or month") }

        let id = cash.persistentModelID
        let page = try CardHistory.load(id, limit: 50, now: now, calendar: calendar, in: context)
        let full = try CardHistory.load(id, limit: 101, now: now, calendar: calendar, in: context)
        let ids = full.entries.map(\.persistentModelID)
        guard page.hasMore, !full.hasMore, ids.count == 101, Set(ids).count == 101,
              page.entries.map(\.persistentModelID) == Array(ids.prefix(50)), !context.hasChanges
        else { fatalError("Card history changed the store or lost tied entries") }
        context.delete(cash)
        try context.save()
        do {
            _ = try CardHistory.load(id, limit: 50, now: now, calendar: calendar, in: context)
            fatalError("Deleted card still has a history")
        } catch AssetError.missing {}
    }
}

// Frozen SQLite fixtures. Keep these declarations independent of future model changes.
private enum Legacy {
    @Model
    final class StoredNotice {
        var source: String
        var title: String
        var subtitle: String
        var body: String
        var receivedAt: Date
        var processed = false
        var direction: String?
        var amount: Int64?
        var balance: Int64?
        var accountLast4: String?
        var memo: String?
        var reviewReason: String?
        var possibleDuplicate = false

        init(_ notice: BankNotice) {
            source = notice.source.rawValue
            title = notice.title
            subtitle = notice.subtitle
            body = notice.body
            receivedAt = notice.receivedAt
            processed = true
            direction = "incoming"
            amount = 5_000
            balance = 15_000
            memo = "Giao dịch mẫu"
        }
    }

    @Model
    final class StoredAsset {
        var name: String
        var isAutomatic: Bool
        var amount: Int64 = 0
        var updatedAt: Date?
        var colorIndex: Int
        var sortOrder: Int

        init() {
            name = "Tiết kiệm"
            isAutomatic = false
            colorIndex = 0
            sortOrder = 2
            amount = 42_000
            updatedAt = Date()
        }
    }
}

private enum Legacy13 {
    @Model
    final class StoredNotice {
        var syncID: String?
        var source: String
        var title: String
        var subtitle: String
        var body: String
        var receivedAt: Date
        var processed = false
        var direction: String?
        var amount: Int64?
        var balance: Int64?
        var accountLast4: String?
        var memo: String?
        var reviewReason: String?
        var possibleDuplicate = false

        init(_ notice: BankNotice) {
            syncID = "saved"
            source = notice.source.rawValue
            title = notice.title
            subtitle = notice.subtitle
            body = notice.body
            receivedAt = notice.receivedAt
            processed = true
            direction = "incoming"
            amount = 5_000
            balance = 15_000
            memo = "Giao dịch mẫu"
        }
    }

    @Model
    final class PendingSheetDeletion {
        var syncID: String

        init() {
            syncID = "deleted"
        }
    }
}

// Last store before the credit relationship. Keep the two wallet inverses in this fixture.
private enum BeforeCredits {
    @Model final class StoredNotice {
        var syncID: String?
        var source: String
        var title: String
        var subtitle: String
        var body: String
        var receivedAt: Date
        var arrivedAt: Date?
        var processed = false
        var direction: String?
        var amount: Int64?
        var balance: Int64?
        var accountLast4: String?
        var memo: String?
        var reviewReason: String?
        var possibleDuplicate = false
        var repeatGroup: String?
        var countedByUser = false
        var matchesEntry = false
        var categoryID: String?
        var categoryName: String?
        var enteredAt: Date?
        var card: StoredAsset?
        var cardDelta: Int64 = 0
        var isManual = false

        init() {
            source = "manual"
            title = ""
            subtitle = ""
            body = ""
            let now = Date()
            receivedAt = now
            enteredAt = now
            processed = true
            isManual = true
            direction = "outgoing"
            amount = 200
            cardDelta = -200
        }
    }

    @Model final class StoredAsset {
        @Relationship(deleteRule: .nullify, inverse: \StoredNotice.card) var entries: [StoredNotice]?
        @Relationship(deleteRule: .nullify, inverse: \EntryPreference.lastCard) var preferences: [EntryPreference]?
        var name: String
        var isAutomatic: Bool
        var amount: Int64 = 0
        var updatedAt: Date?
        var holdingsData: Data?
        var usesGoldTrades = false
        var colorIndex: Int
        var sortOrder: Int

        init() {
            name = "Tiết kiệm"
            isAutomatic = false
            amount = 1_000
            colorIndex = 0
            sortOrder = 0
            updatedAt = Date().addingTimeInterval(-60)
        }
    }

    @Model final class EntryPreference {
        var lastCard: StoredAsset?
        init() {}
    }

    @MainActor static func checkMigration() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".store")
        try autoreleasepool {
            let schema = Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                                 StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                                 StoredCategory.self, EntryPreference.self])
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let container = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(container)
            let wallet = StoredAsset()
            let row = StoredNotice()
            let preference = EntryPreference()
            context.insert(wallet)
            context.insert(row)
            context.insert(preference)
            row.card = wallet
            preference.lastCard = wallet
            try AfterSave.saveOnly(context)
        }
        let container = try NoticeStore.openStore(at: url)
        let context = container.mainContext
        guard let wallet = try EntryStore.cards(in: context).first, wallet.amount == 800,
              try EntryStore.newDraft(in: context).card == .asset(wallet.id),
              let entry = try NoticeSnapshotQueries.fetchAll(in: context).first,
              entry.creditID == nil, entry.transfer == nil, entry.isCounted, entry.cardID == wallet.id
        else { fatalError("Migration lost the wallet entry or its preference") }

        let midnight = LedgerFormat.vietnamCalendar.startOfDay(for: Date())
        DailyTotal.record(in: context, now: midnight.addingTimeInterval(-86_401))
        DailyTotal.record(in: context, now: midnight)
        let days = try context.fetch(FetchDescriptor<DailyTotal>(sortBy: [SortDescriptor(\.day)]))
        guard days.map(\.day) == [midnight.addingTimeInterval(-172_800), midnight]
        else { fatalError("Daily record filled a missing day or used the wrong time zone") }
    }
}

private enum Legacy14 {
    @Model final class StoredNotice {
        var syncID: String?
        var source: String
        var title: String
        var subtitle: String
        var body: String
        var receivedAt: Date
        var arrivedAt: Date?

        var processed = false
        var direction: String?
        var amount: Int64?
        var balance: Int64?
        var accountLast4: String?
        var memo: String?
        var reviewReason: String?
        var possibleDuplicate = false
        var repeatGroup: String?
        var countedByUser = false
        var matchesEntry = false
        var categoryID: String?
        var categoryName: String?
        var enteredAt: Date?
        var coveredAt: Date?
        var card: StoredAsset?
        var cardDelta: Int64 = 0
        var credit: StoredCredit?
        var creditAt: Date?
        var isCreditOpening = false
        var transferKind: String?

        var isManual = false

        init(_ date: Date) {
            syncID = "payment"
            source = "manual"
            title = ""
            subtitle = ""
            body = ""
            receivedAt = date
            isManual = true
            processed = true
            direction = "outgoing"
            amount = 200
            enteredAt = date
            cardDelta = -200
            creditAt = date
            transferKind = "Trả nợ"
        }
    }

    @Model final class StoredAsset {
        @Relationship(deleteRule: .nullify, inverse: \StoredNotice.card) var entries: [StoredNotice]?
        @Relationship(deleteRule: .nullify, inverse: \EntryPreference.lastCard) var preferences: [EntryPreference]?
        var name: String
        var isAutomatic: Bool
        var amount: Int64 = 0
        var updatedAt: Date?
        var holdingsData: Data?
        var usesGoldTrades: Bool = false
        var colorIndex: Int
        var sortOrder: Int

        init(_ date: Date) {
            name = "Tiền mặt, MoMo"
            isAutomatic = false
            amount = 1_000
            updatedAt = date
            colorIndex = 3
            sortOrder = 1
        }
    }

    @Model final class EntryPreference {
        var lastCard: StoredAsset?

        init() {}
    }

    @Model final class StoredCredit {
        @Relationship(deleteRule: .nullify, inverse: \StoredNotice.credit) var entries: [StoredNotice]?
        var reminderID: String
        var rawKind: String
        var name: String
        var typed: Int64 = 0
        var typedAt: Date
        var createdAt: Date
        var updatedAt: Date
        var dueDateKey: Int?
        var dueDay: Int?
        var statementDay: Int?
        var settledStatement: Int?
        var limit: Int64?
        var installment: Int64?
        var planData: Data?
        var paymentsAreSpending = false
        var spendingCategoryID: String?
        var note = ""
        var remindersOn = true
        var reminderDays: [Int] = []
        var hour = 9
        var minute = 0
        var colorIndex: Int

        init(_ date: Date) {
            reminderID = "sample"
            rawKind = "loan"
            name = "Khoản mẫu"
            typed = 500
            typedAt = date
            createdAt = date
            updatedAt = date
            colorIndex = 1
        }
    }

    @Model final class DailyTotal {
        @Attribute(.unique) var day: Date
        var assets: Int64
        var debts: Int64
        var lent: Int64
        var overpaid: Int64 = 0

        init(_ date: Date) {
            day = date
            assets = 800
            debts = 300
            lent = 0
            overpaid = 10
        }
    }

    @Model final class PendingSheetDeletion {
        var syncID: String

        init() { syncID = "removed" }
    }

    @Model final class StoredCategory {
        var key = ""
        var name = ""
        var direction = ""

        init() {}
    }

    @Model final class StoredGoldDay {
        var code: String
        var day: Date
        var buy: Int64
        var sell: Int64

        init() {
            code = ""
            day = Date()
            buy = 0
            sell = 0
        }
    }

    @Model final class StoredCoinPrice {
        var coinID: String
        // Keep every decimal digit even when the backing SQLite store uses floating point.
        var vnd: String
        var date: Date

        init() {
            coinID = ""
            vnd = ""
            date = Date()
        }
    }

    @Model final class StoredGoldTrade {
        var syncID: String
        var entryOrder: Int
        var isBuy: Bool
        var code: String
        var quantity: String // Preserve Decimal precision in SQLite, as for StoredCoinPrice.
        var pricePerChi: Int64
        var date: Date
        var note: String

        init() {
            syncID = ""
            entryOrder = 0
            isBuy = true
            code = ""
            quantity = ""
            pricePerChi = 0
            date = Date()
            note = ""
        }
    }

    @Model final class PendingGoldDeletion {
        var syncID: String

        init() { syncID = "" }
    }

    @MainActor static func checkMigration() throws {
        let folder = try BackupArchive.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notices.store")
        try autoreleasepool {
            let schema = Schema([StoredNotice.self, StoredAsset.self, PendingSheetDeletion.self,
                                 StoredGoldDay.self, StoredCoinPrice.self, StoredGoldTrade.self, PendingGoldDeletion.self,
                                 StoredCategory.self, EntryPreference.self, StoredCredit.self, DailyTotal.self])
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            let store = try ModelContainer(for: schema, configurations: [config])
            let context = ModelContext(store)
            let date = Date().addingTimeInterval(-120)
            let wallet = StoredAsset(date)
            let credit = StoredCredit(date)
            let row = StoredNotice(date.addingTimeInterval(60))
            context.insert(wallet)
            context.insert(credit)
            context.insert(row)
            context.insert(DailyTotal(date))
            context.insert(PendingSheetDeletion())
            row.card = wallet
            row.credit = credit
            try context.save()
        }
        try EntryDemo.check14(at: url)
    }
}

extension EntryDemo {
    static func check14(at url: URL) throws {
        let store = try NoticeStore.openStore(at: url)
        let context = store.mainContext
        guard let row = try context.fetch(FetchDescriptor<StoredNotice>()).first,
              let wallet = row.card, let credit = row.credit,
              credit.reminderID == "sample", credit.status(now: Date()).owed == 300,
              row.syncID == "payment", row.transferKind == Transfer.payDebt.rawValue,
              row.otherCard == nil, row.joinID == nil, row.templateVersion == nil, !row.missingTemplate,
              wallet.role == .cash, wallet.wallet(bank: nil).amount == 800,
              let day = try context.fetch(FetchDescriptor<DailyTotal>()).first,
              day.assets == 800, day.debts == 300, day.overpaid == 10,
              try context.fetch(FetchDescriptor<PendingSheetDeletion>()).first?.syncID == "removed"
        else { fatalError("Migration lost a 1.4 payment, daily total or deletion") }
        try AssetStore.rename("Ví đã đổi tên", id: wallet.persistentModelID, in: context)
        guard try EntryStore.newDraft(in: context).card == .asset(wallet.persistentModelID)
        else { fatalError("Renaming lost the migrated wallet role") }
        try checkCardMoves(in: context)
    }
}
#endif
