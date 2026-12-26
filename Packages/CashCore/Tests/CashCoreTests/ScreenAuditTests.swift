#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import XCTest
@testable import CashCore

final class ScreenAuditTests: XCTestCase {
    private typealias Line = ScreenReading.Line
    private typealias Book = Posting<String>
    private let calendar = Prices.calendar

    private func at(_ key: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: key / 10000, month: key / 100 % 100,
                                           day: key % 100, hour: hour, minute: minute))!
    }

    private func line(_ text: String, _ y: CGFloat, _ x: CGFloat = 0.1, _ width: CGFloat = 0.36) -> Line {
        Line(text: text, box: CGRect(x: x, y: y, width: width, height: 0.02))
    }

    private func payment(_ date: Date, shop: String = "Quầy Lam", slack: TimeInterval = 0) -> ScreenReading.Notice {
        .init(title: "Thanh toán \(shop) thành công",
              body: "Bạn đã thực hiện thanh toán thành công cho \(shop) với số tiền 20.000 đ. Nhấn để kiểm tra giao dịch ngay bạn nhé.",
              date: date, slack: slack)
    }

    private func row(_ id: String, _ notice: BankNotice) throws -> Book.Row {
        guard case .parsed(let tx) = BankParser.parse(notice) else {
            throw Book.Failure.unavailable
        }
        var item = Book.Row(id: id, date: notice.receivedAt, amount: tx.amount, direction: tx.direction)
        item.notice = notice
        item.arrivedAt = notice.receivedAt
        item.syncID = id
        item.balance = tx.balance
        return item
    }

    private func debit(_ date: Date) throws -> Book.Row {
        try row("bank", BankNotice(source: .techcombank, title: "- VND 20,000", subtitle: "",
                                   body: "Thanh toán", receivedAt: date))
    }

    private func book() -> Book {
        Book(cards: [.init(id: "wallet", role: .cash, typed: 200_000, updatedAt: at(20261225))])
    }

    func testReceiptPagePushBankWhenPushArrivesBeforeImport() throws {
        enum Source: String, CaseIterable { case receipt, page, push, bank }
        func orders(_ remaining: [Source]) -> [[Source]] {
            if remaining.isEmpty { return [[]] }
            return remaining.flatMap { first in
                orders(remaining.filter { $0 != first }).map { [first] + $0 }
            }
        }
        let now = at(20261226, 12)
        let event = at(20261226, 10)
        let permutations = orders(Source.allCases).filter { order in
            order.firstIndex(of: .push)! < order.firstIndex(of: .page)!
        }
        XCTAssertEqual(permutations.count, 12)
        for order in permutations {
            var ledger = book()
            for source in order {
                switch source {
                case .receipt:
                    var receipt = Book.Row(id: "receipt", date: event, amount: 20_000, direction: .outgoing)
                    receipt.card = "wallet"
                    receipt.syncID = receipt.id
                    try ledger.apply(.entry(receipt), now: now)
                case .page:
                    let candidate = try row("page", XCTUnwrap(payment(event).input))
                    XCTAssertEqual(ledger.moMoMatches(in: [candidate]).existing, [candidate.id])
                case .push:
                    try ledger.apply(.notice(try row("push", XCTUnwrap(payment(event.addingTimeInterval(30)).input))), now: now)
                case .bank:
                    try ledger.apply(.notice(try debit(event.addingTimeInterval(10))), now: now)
                }
            }
            XCTAssertEqual(ledger.rows.values.filter { $0.item.isCounted }.count, 1,
                           order.map(\.rawValue).joined(separator: ", "))
        }
    }

    func testDifferentShopsAreNotAutomaticallyExisting() throws {
        let prior = try row("push", XCTUnwrap(payment(at(20261226, 10)).input))
        let next = try row("page", XCTUnwrap(payment(at(20261226, 10, 4), shop: "Quầy Cam").input))
        let matches = Book(rows: [prior]).moMoMatches(in: [next])
        XCTAssertTrue(matches.existing.isEmpty)
        XCTAssertEqual(matches.possible, [next.id])
        var edge = next
        edge.date = prior.date.addingTimeInterval(70 * 60)
        XCTAssertEqual(Book(rows: [prior]).moMoMatches(in: [edge]).possible, [next.id])
        edge.date = edge.date.addingTimeInterval(1)
        XCTAssertTrue(Book(rows: [prior]).moMoMatches(in: [edge]).possible.isEmpty)
        let normalized = BankNotice(source: .momo, title: "", subtitle: "",
                                    body: prior.notice!.body.folding(options: .diacriticInsensitive, locale: nil)
                                        .uppercased().replacingOccurrences(of: ".", with: " "),
                                    receivedAt: next.date)
        var copy = next
        copy.notice = normalized
        XCTAssertEqual(Book(rows: [prior]).moMoMatches(in: [copy]).existing, [copy.id])
    }

    func testBankOnlySaveCannotSilentlyDebitTheWallet() throws {
        let now = at(20261226, 12)
        var ledger = book()
        try ledger.apply(.notice(try debit(at(20261226, 10))), now: now)
        let push = try row("push", XCTUnwrap(payment(at(20261226, 10, 7)).input))
        try ledger.apply(.notice(push), now: now)
        XCTAssertEqual(ledger.rows["push"]?.possibleDuplicate, true)
        let before = ledger
        let page = try row("page", XCTUnwrap(payment(at(20261226, 9, 53), shop: "Quầy Cam").input))
        try ledger.apply(.notices([page]), now: now)
        XCTAssertTrue(ledger.rows[page.id]?.possibleDuplicate == true)
        XCTAssertFalse(ledger.preservesLedger(before))
    }

    func testOnlyBankCoverageCanChangeAnExistingPosting() throws {
        let now = at(20261226, 12)
        var bank = try debit(now)
        bank.balance = 500_000
        let hand = Book.Row(id: "manual", date: now, amount: 20_000, direction: .outgoing)
        let before = Book(rows: [bank, hand])
        let page = try row("page", XCTUnwrap(payment(now).input))
        var covered = before
        try covered.apply(.notices([page]), now: now)
        XCTAssertEqual(covered.rows[hand.id]?.coveredAt, now)
        XCTAssertTrue(covered.preservesLedger(before))
        var changed = hand
        changed.delta = -20_000
        XCTAssertFalse(Book(rows: [bank, changed]).preservesLedger(before))
    }

    private func readNotice(_ stamp: String, taken: Date) throws -> ScreenReading.Notice {
        let sample = payment(taken)
        let input = [line("Thông báo", 0.06), line("Thanh toán • " + stamp, 0.21),
                     line(sample.title, 0.25), line(sample.body, 0.30)]
        guard case .notices(let items)? = ScreenReading.read(input, capturedAt: taken, calendar: calendar),
              items.count == 1 else { throw Book.Failure.unavailable }
        return items[0]
    }

    func testHourRoundingCannotDuplicateAnEarlierPageOnRescan() throws {
        // One payment at 10:01. The displayed age changes between screenshots.
        let first = try readNotice("2 giờ trước", taken: at(20261226, 12, 50))
        let second = try readNotice("3 giờ trước", taken: at(20261226, 13, 2))
        var ledger = book()
        let saved = try row(first.newID(), XCTUnwrap(first.input))
        try ledger.apply(.notices([saved]), now: at(20261226, 12, 51))
        let again = try row("again", XCTUnwrap(second.input))
        let matches = ledger.moMoMatches(in: [again], slack: [again.id: second.slack])
        XCTAssertEqual(matches.possible, [again.id])
        XCTAssertTrue(matches.existing.isEmpty)
        let exact = try row("exact", XCTUnwrap(payment(saved.date).input))
        XCTAssertEqual(ledger.moMoMatches(in: [exact]).possible, [exact.id])
        XCTAssertEqual(Book(rows: [exact]).moMoMatches(in: [again], slack: [again.id: 3600]).possible, [again.id])
    }

    func testUnknownCaptureRequiresAnExplicitDay() throws {
        let sample = payment(at(20261226))
        for stamp in ["1 phút trước", "2 giờ trước", "10:00", "10:00 Hôm qua", "10:00 Hôm nay", "10:00 24/12", "10:00 24/12/2026"] {
            let lines = [line("Thông báo", 0.06), line("Thanh toán • " + stamp, 0.21),
                         line(sample.title, 0.25), line(sample.body, 0.30)]
            guard case .notices(let items)? = ScreenReading.read(lines.shuffled(), capturedAt: nil, calendar: calendar,
                                                                now: at(20261226)) else { return XCTFail() }
            let notice = try XCTUnwrap(items.first)
            XCTAssertEqual(notice.date, stamp.contains("/") ? at(20261224, 10) : nil)
            XCTAssertEqual(notice.input == nil, !stamp.contains("/"))
        }
    }

    func testYearBoundaryWithKnownCaptureAndExplicitYesterday() throws {
        let taken = at(20270101, 0, 1)
        for stamp in ["2 phút trước", "23:59 Hôm qua", "23:59 31/12"] {
            XCTAssertEqual(try readNotice(stamp, taken: taken).date, at(20261231, 23, 59))
        }
    }

    func testOrphanTitleAndBodyCannotBorrowThePreviousTimestamp() {
        let sample = payment(at(20261226, 10))
        let input = [line("Thông báo", 0.05), line("Nhận tiền • 11:30 Hôm nay", 0.18),
                     line(sample.title, 0.55), line(sample.body, 0.60)]
        XCTAssertEqual(ScreenReading.read(input, capturedAt: at(20261226, 12)), .notices([]))
    }

    func testMissingBalanceCannotBorrowFarRightBadge() {
        let input = [line("Số dư khả dụng", 0.10), line("5", 0.10, 0.91, 0.04),
                     line("Tổng hạn mức 20.000.000", 0.23), line("Hóa đơn cần thanh toán", 0.32),
                     line("đ1.250.000", 0.37), line("Ngày đến hạn 11 tháng 01 2027", 0.45)]
        XCTAssertNil(ScreenReading.read(input, capturedAt: at(20261226)))
        var distant = input
        distant[1] = line("5", 0.15, 0.47, 0.04)
        XCTAssertNil(ScreenReading.read(distant))
        distant[1] = line("5", 0.21, 0.12, 0.04)
        XCTAssertNil(ScreenReading.read(distant))
    }

    func testMissingReceiverCannotBecomeSaveAction() {
        let input = [line("Giao dịch thành công", 0.10), line("20.000 đ", 0.15),
                     line("10:00 - 26/12/2026 - Mã giao dịch: #1234", 0.22),
                     line("Từ", 0.32), line("Ví mẫu", 0.37), line("Tới", 0.46),
                     line("Lưu người nhận", 0.53)]
        for action in ["Lưu người nhận", "Chia sẻ", "Chuyển thêm", "Chia tiền"] {
            let lines = Array(input.dropLast()) + [line(action, 0.53)]
            XCTAssertNil(ScreenReading.read(lines.shuffled(), capturedAt: at(20261226, 12)))
        }
    }

    func testBillIsReducedByPaymentOnlyAndExpiresAtClose() {
        let scan = at(20261208)
        let terms = CreditTerms(kind: .card, schedule: .monthly(dueDay: 15, statementDay: 5))
        let entries = [CreditEntry(amount: -200_000, date: at(20261210), since: at(20261210)),
                       CreditEntry(amount: 50_000, date: at(20261211), since: at(20261211))]
        func status(_ now: Date) -> CreditStatus {
            Credit.status(typed: 900_000, typedAt: scan, billed: 300_000, createdAt: at(20261101),
                          terms: terms, entries: entries, settledStatement: nil, now: now, calendar: calendar)
        }
        XCTAssertEqual(status(at(20261212)).state, .toPay(amount: 100_000, daysLeft: 3))
        XCTAssertEqual(status(at(20270106)).state, .toPay(amount: 750_000, daysLeft: 9))
    }

    func testChangingDueDayCannotReviveLastMonthsZeroBill() {
        let scan = at(20261220)
        let today = at(20270107)
        let original = CreditSchedule.monthly(dueDay: 25, statementDay: nil)
        let changed = CreditSchedule.monthly(dueDay: 8, statementDay: nil)
        XCTAssertTrue(Credit.isCurrentDue(at(20261225), schedule: original, now: scan, calendar: calendar))
        XCTAssertFalse(Credit.isCurrentDue(at(20261225), schedule: changed, now: today, calendar: calendar))
        XCTAssertFalse(Credit.isCurrentDue(at(20270208), schedule: changed, now: today, calendar: calendar))
        let bill = Credit.retainedBill(0, from: original, to: changed)
        XCTAssertNil(bill)
        let status = Credit.status(typed: 900_000, typedAt: scan, billed: bill, createdAt: at(20261101),
                                   terms: CreditTerms(kind: .card, schedule: changed), entries: [],
                                   settledStatement: nil, now: today, calendar: calendar)
        XCTAssertEqual(status.state, .toPay(amount: 900_000, daysLeft: 1))
        XCTAssertNil(Credit.retainedBill(0, from: original, to: .monthly(dueDay: 25, statementDay: 5)))
    }

    func testOldPeerScheduleEditMustNotReuseBillForAnotherCycle() throws {
        let scan = SyncRecord(kind: .credit, id: "sample", fields: [
            "typed": .integer(900_000), "typedAt": .date(at(20261220)), "dueDay": .integer(25),
            "billed": .integer(0)
        ])
        let wire = String(decoding: try scan.encoded(), as: UTF8.self)
        let edited = wire.replacingOccurrences(of: #""dueDay":25"#, with: #""dueDay":8"#)
        let received = try SyncRecord(decoding: Data(edited.utf8))
        XCTAssertEqual(received.fields["dueDay"], .integer(8))
        let closed = wire.replacingOccurrences(of: #""dueDay":25"#, with: #""dueDay":25,"statementDay":5"#)
        XCTAssertNil(try SyncRecord(decoding: Data(closed.utf8)).fields["billed"])
        var base = scan
        base.fields["billed"] = nil
        let merged = try SyncMerge.record(base: base, local: scan, remote: .upsert(received))
        XCTAssertNil(merged?.fields["billed"])
        XCTAssertNil(received.fields["billed"])
        var newer = scan
        newer.fields["typed"] = .integer(800_000)
        let corrected = try SyncMerge.record(base: scan, local: received, remote: .upsert(newer))
        XCTAssertEqual(corrected?.fields["typed"], .integer(800_000))
        XCTAssertEqual(corrected?.fields["dueDay"], .integer(8))
        XCTAssertNil(corrected?.fields["billed"])
    }

    func testOldPeerRetypeDiscardsBillEvenWhenBalanceUnchanged() throws {
        let scan = SyncRecord(kind: .credit, id: "sample", fields: [
            "typed": .integer(900_000), "typedAt": .double(100), "billed": .integer(300_000)
        ])
        let wire = String(decoding: try scan.encoded(), as: UTF8.self)
        let edited = wire.replacingOccurrences(of: #""typedAt":100"#, with: #""typedAt":200"#)
        let received = try SyncRecord(decoding: Data(edited.utf8))
        XCTAssertEqual(received.fields["typedAt"]?.dateValue, Date(timeIntervalSinceReferenceDate: 200))
        XCTAssertNil(received.fields["billed"])
    }
}
