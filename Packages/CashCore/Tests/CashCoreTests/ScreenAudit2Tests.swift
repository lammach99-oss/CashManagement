#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import XCTest
@testable import CashCore

final class ScreenAudit2Tests: XCTestCase {
    private typealias Book = Posting<String>
    private let calendar = Prices.calendar

    private func time(_ hour: Int, _ minute: Int = 0, day: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func ledger() -> Book {
        Book(cards: [.init(id: "cash", role: .cash, typed: 200_000, updatedAt: time(10)),
                     .init(id: "auto", role: .automatic)])
    }

    private func row(_ id: String, _ input: BankNotice) throws -> Book.Row {
        guard case .parsed(let tx) = BankParser.parse(input) else { throw Book.Failure.unavailable }
        var result = Book.Row(id: id, date: input.receivedAt, amount: tx.amount, direction: tx.direction)
        result.syncID = id
        result.notice = input
        result.arrivedAt = input.receivedAt
        result.balance = tx.balance
        return result
    }

    private func shop(_ id: String, at date: Date) throws -> Book.Row {
        try row(id, BankNotice(source: .momo, title: "Thanh toán Quầy \(id) thành công", subtitle: "",
                               body: "Bạn đã thực hiện thanh toán thành công cho Quầy \(id) với số tiền 20.000 đ. Nhấn để kiểm tra giao dịch ngay bạn nhé.",
                               receivedAt: date))
    }

    private func bank(_ id: String, at date: Date, balance: Int64? = nil) throws -> Book.Row {
        var result = try row(id, BankNotice(source: .techcombank, title: "- VND 20,000",
                                             subtitle: "", body: "Chi mẫu", receivedAt: date))
        result.balance = balance
        return result
    }

    func testOrdinaryEqualPaymentsBeforeAtAndAfterTypedBalance() throws {
        let before = ledger()
        let items = try [shop("A", at: time(9)), shop("B", at: time(10)),
                         shop("C", at: time(11)), shop("D", at: time(11))]
        var after = before
        try after.apply(.notices(items), now: time(12))
        XCTAssertTrue(after.preservesLedger(before))
        XCTAssertEqual(after.wallet("cash")?.amount, 160_000)
        XCTAssertEqual(after.rows.values.filter { $0.item.isCounted }.count, 4)
        XCTAssertEqual(after.moMoMatches(in: items).existing, Set(items.map(\.id)))
    }

    func testAllHeldAndMixedPagesPreservePreviouslyPostedBankRows() throws {
        var before = ledger()
        let banks = try [bank("first", at: time(9)), bank("second", at: time(11), balance: 500_000)]
        try before.apply(.notices(banks), now: time(12))
        let covered = try [shop("A", at: time(9, 2)), shop("B", at: time(11, 1))]
        let extra = try shop("C", at: time(11, 2))
        for page in [covered, covered + [extra], [extra] + covered] {
            var after = before
            try after.apply(.notices(page), now: time(12))
            XCTAssertTrue(after.preservesLedger(before))
            XCTAssertEqual(after.rows["A"]?.possibleDuplicate, true)
            XCTAssertEqual(after.rows["B"]?.possibleDuplicate, true)
            XCTAssertEqual(after.wallet("auto")?.amount, before.wallet("auto")?.amount)
            XCTAssertEqual(after.wallet("cash")?.amount, page.count == 2 ? 200_000 : 180_000)
        }
    }

    func testExistingManualCoverageAndHeldPageAreStable() throws {
        var before = ledger()
        try before.apply(.notice(try bank("bank", at: time(11), balance: 500_000)), now: time(11))
        var hand = Book.Row(id: "hand", date: time(11), amount: 20_000, direction: .outgoing)
        hand.card = "auto"
        try before.apply(.entry(hand), now: time(11, 1))
        XCTAssertEqual(before.rows["hand"]?.coveredAt, time(11))
        var after = before
        try after.apply(.notices([try shop("A", at: time(11, 2))]), now: time(12))
        XCTAssertTrue(after.preservesLedger(before))
        XCTAssertEqual(after.rows["A"]?.possibleDuplicate, true)
        XCTAssertEqual(after.wallet("auto")?.amount, before.wallet("auto")?.amount)
    }

    // Diagnostic for NoticeStore.review vs record. Only the second row is selected by default.
    func testOmittingAnUncheckedPossibleRowChangesWhichPaymentTheBankCovers() throws {
        var before = ledger()
        try before.apply(.notice(try shop("prior", at: time(9))), now: time(9))
        try before.apply(.notice(try bank("bank", at: time(10, 10))), now: time(10, 10))
        let first = try shop("first", at: time(10, 8))
        let second = try shop("second", at: time(10, 12))
        let matches = before.moMoMatches(in: [first, second])
        XCTAssertTrue(matches.existing.isEmpty)
        XCTAssertEqual(matches.possible, [first.id])
        var all = before
        try all.apply(.notices([first, second]), now: time(12))
        XCTAssertEqual(all.rows[first.id]?.possibleDuplicate, true)
        XCTAssertEqual(all.rows[second.id]?.possibleDuplicate, false)
        var selected = before
        try selected.apply(.notices([second]), now: time(12))
        XCTAssertTrue(selected.preservesLedger(before))
        XCTAssertEqual(selected.rows[second.id]?.possibleDuplicate, true)
        XCTAssertEqual(selected.wallet("cash")?.amount, 200_000)
    }

    func testDifferentIncomingSendersWithSameBodyMustRemainReviewable() throws {
        func incoming(_ id: String, _ minute: Int) throws -> Book.Row {
            try row(id, BankNotice(source: .momo, title: "Nhận tiền chuyển khoản từ VND-TGTT-\(id)",
                                   subtitle: "", body: "Số tiền 20.000 đ, kèm lời nhắn: \"Mẫu\".",
                                   receivedAt: time(11, minute)))
        }
        var book = ledger()
        try book.apply(.notice(try incoming("LAM", 0)), now: time(11))
        let next = try incoming("CAM", 3)
        let match = book.moMoMatches(in: [next])
        XCTAssertTrue(match.existing.isEmpty)
        XCTAssertEqual(match.possible, [next.id])
    }

    // Same initial shape as testOnlyBankCoverageCanChangeAnExistingPosting, with a real wallet.
    func testPreviouslyUnpairedRowsCannotGainMoneyDuringHeldOnlyImport() throws {
        let debit = try bank("bank", at: time(11), balance: 500_000)
        var manual = Book.Row(id: "hand", date: time(11, 2), amount: 20_000, direction: .outgoing)
        manual.card = "auto"
        manual.enteredAt = manual.date
        manual.delta = -20_000
        let before = Book(rows: [debit, manual], cards: [.init(id: "auto", role: .automatic),
                                                        .init(id: "cash", role: .cash)])
        var after = before
        try after.apply(.notices([try shop("new", at: time(11, 1))]), now: time(12))
        XCTAssertEqual(after.rows["new"]?.possibleDuplicate, true)
        XCTAssertEqual(before.wallet("auto")?.amount, 480_000)
        if after.preservesLedger(before) {
            XCTAssertEqual(after.wallet("auto")?.amount, before.wallet("auto")?.amount)
        }
    }

    private func line(_ text: String, _ y: CGFloat, _ x: CGFloat = 0.1, _ width: CGFloat = 0.3) -> ScreenReading.Line {
        .init(text: text, box: CGRect(x: x, y: y, width: width, height: 0.02))
    }

    func testUnknownCaptureKeepsRelativeRowDisabledBesideExactRow() throws {
        let lines = [line("Thông báo", 0.06), line("Thanh toán • 2 giờ trước", 0.15),
                     line("Mẫu A", 0.19), line("Nội dung.", 0.23),
                     line("Thanh toán • 09:15 12/12/2026", 0.34),
                     line("Mẫu B", 0.38), line("Nội dung.", 0.42)]
        guard case .notices(let items)? = ScreenReading.read(lines, capturedAt: nil, calendar: calendar,
                                                             now: time(12)) else { return XCTFail() }
        XCTAssertEqual(items.map(\.date), [nil, time(9, 15)])
        XCTAssertNil(items.first?.input)
        XCTAssertEqual(items.last?.input?.receivedAt, time(9, 15))
    }

    func testVietnameseWordCannotBecomeZeroDueAfterFolding() {
        func read(_ amount: String) -> ScreenReading? {
            let lines = [line("Số dư hiện tại", 0.2), line("VND 900,000", 0.24),
                         line("Hạn mức khả dụng", 0.3), line("VND 500,000", 0.34),
                         line("Thanh toán đến hạn", 0.2, 0.55), line(amount, 0.24, 0.55),
                         line("15 Dec 2026", 0.28, 0.55)]
            return ScreenReading.read(lines, capturedAt: time(12), calendar: calendar)
        }
        XCTAssertEqual(read("VND O"), .debt(owed: 900_000, limit: nil, toPay: 0, due: time(0, day: 15)))
        XCTAssertNil(read("đó"))
        XCTAssertNil(read("đồ"))
    }

    func testTwoAmountsInReceiptHeaderEvenWhenSecondIsRightAligned() {
        let receipt = [line("Giao dịch thành công", 0.10), line("20.000 đ", 0.14),
                       line("11:00 - 12/12/2026 - Mã giao dịch: #1234", 0.23, 0.05, 0.88),
                       line("Từ", 0.32), line("Ví mẫu", 0.36), line("Tới", 0.45), line("Quầy mẫu", 0.49)]
        XCTAssertNotNil(ScreenReading.read(receipt))
        XCTAssertNil(ScreenReading.read(receipt + [line("50.000 đ", 0.18, 0.7, 0.2)]))
    }

    private var terms: CreditTerms {
        CreditTerms(kind: .card, schedule: .monthly(dueDay: 15, statementDay: 5))
    }

    private func status(_ amount: Int64, _ bill: Int64, at date: Date, entries: [CreditEntry], settled: Int? = nil) -> CreditStatus {
        Credit.status(typed: amount, typedAt: date, billed: bill, createdAt: time(0, day: 1),
                      terms: terms, entries: entries, settledStatement: settled, now: time(12), calendar: calendar)
    }

    func testHandCorrectionCarriesOnlyUnpaidRemainderThenAppliesLaterMovements() {
        let first = CreditEntry(amount: -100_000, date: time(9), since: time(9))
        let before = status(900_000, 300_000, at: time(8), entries: [first])
        guard case .toPay(let remaining, _) = before.state else { return XCTFail() }
        XCTAssertEqual(remaining, 200_000)
        let spend = CreditEntry(amount: 80_000, date: time(11), since: time(11))
        let second = CreditEntry(amount: -50_000, date: time(11, 5), since: time(11, 5))
        let after = status(850_000, remaining, at: time(10), entries: [first, spend, second])
        XCTAssertEqual(after.owed, 880_000)
        XCTAssertEqual(after.state, .toPay(amount: 150_000, daysLeft: 3))
    }

    // Model the zero remainder and kept settledStatement written by CreditStore.save.
    func testHandCorrectionAfterPaymentDoesNotRestartThisCyclesReminders() {
        let paid = CreditEntry(amount: -300_000, date: time(9), since: time(9))
        let before = status(900_000, 300_000, at: time(8), entries: [paid])
        XCTAssertEqual(before.state, .settled)
        let after = status(620_000, 0, at: time(10), entries: [paid], settled: before.statementKey)
        func alerts(_ value: CreditStatus) -> [CreditReminder] {
            Credit.reminders(status: value, terms: terms, daysBefore: [1, 0], hour: 9, minute: 0,
                             cycles: 1, now: time(12), calendar: calendar)
        }
        XCTAssertTrue(alerts(before).isEmpty)
        XCTAssertTrue(alerts(after).isEmpty)
    }

    func testScheduleEditDoesNotEraseFreshBillOnSameNewSchedule() throws {
        let base = SyncRecord(kind: .credit, id: "sample", fields: [
            "typed": .integer(900_000), "typedAt": .date(time(8)), "dueDay": .integer(16),
            "statementDay": .integer(5), "billed": .integer(100_000)
        ])
        var edit = base
        edit.fields["dueDay"] = .integer(15)
        edit.fields["billed"] = nil
        var fresh = edit
        fresh.fields["typed"] = .integer(800_000)
        fresh.fields["typedAt"] = .date(time(10))
        fresh.fields["billed"] = .integer(200_000)
        for (local, remote) in [(fresh, edit), (edit, fresh)] {
            let merged = try XCTUnwrap(SyncMerge.record(base: base, local: local, remote: .upsert(remote)))
            XCTAssertEqual(merged.fields["typed"], .integer(800_000))
            XCTAssertEqual(merged.fields["dueDay"], .integer(15))
            XCTAssertEqual(merged.fields["billed"], .integer(200_000))
        }
    }

    func testOldPeerPassThroughRenamePreservesBillButCloseEditDropsIt() throws {
        let scan = SyncRecord(kind: .credit, id: "sample", fields: [
            "name": .string("A"), "typed": .integer(900_000), "typedAt": .date(time(8)),
            "dueDay": .integer(15), "statementDay": .integer(5), "billed": .integer(200_000)
        ])
        let wire = String(decoding: try scan.encoded(), as: UTF8.self)
        let rename = wire.replacingOccurrences(of: #""name":"A""#, with: #""name":"B""#)
        let renamed = try SyncRecord(decoding: Data(rename.utf8))
        XCTAssertEqual(renamed.fields["name"], .string("B"))
        XCTAssertEqual(renamed.fields["billed"], .integer(200_000))
        let changed = rename.replacingOccurrences(of: #""statementDay":5"#, with: #""statementDay":6"#)
        let rescheduled = try SyncRecord(decoding: Data(changed.utf8))
        XCTAssertEqual(rescheduled.fields["statementDay"], .integer(6))
        XCTAssertNil(rescheduled.fields["billed"])
    }
}
