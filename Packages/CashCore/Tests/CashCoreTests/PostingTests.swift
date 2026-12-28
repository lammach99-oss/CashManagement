@testable import CashCore
import Foundation
import XCTest

final class PostingTests: XCTestCase {
    typealias Book = Posting<String>
    typealias Row = Book.Row
    let now = Date(timeIntervalSince1970: 200_000)
    func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    func entry(_ id: String, _ seconds: Double, _ amount: Int64 = 123,
               _ direction: Direction = .outgoing, card: String? = nil) -> Row {
        var row = Row(id: id, date: time(seconds), amount: amount, direction: direction)
        row.card = card
        return row
    }

    func notice(_ id: String, _ seconds: Double, _ amount: Int64 = 123,
                _ direction: Direction = .outgoing, balance: Int64? = nil,
                source: BankSource = .techcombank, body: String = "") -> Row {
        var row = entry(id, seconds, amount, direction)
        row.notice = BankNotice(source: source, title: "Test", subtitle: "", body: body, receivedAt: row.date)
        row.balance = balance
        return row
    }

    func testDuplicateOfflinePurchaseCoversOnlyOneOfTwoDebitsUntilCounted() throws {
        var peer = entry("peer", 100)
        peer.possibleDuplicate = true
        var book = Book(rows: [entry("mine", 90), peer,
                               notice("first", 120, balance: 900), notice("second", 3_720, balance: 777)])
        func covered() -> Int { book.rows.values.filter { $0.notice != nil && $0.matchesEntry }.count }
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(covered(), 1)
        XCTAssertTrue(book.rows["second"]?.item.isCounted == true)
        try book.apply(.count("peer", true), now: now)
        XCTAssertEqual(covered(), 2)
        XCTAssertTrue(book.rows["peer"]?.item.isCounted == true)
        try book.apply(.count("peer", false), now: now)
        XCTAssertEqual(covered(), 1)
        XCTAssertEqual(book.rows["peer"]?.possibleDuplicate, true)
        XCTAssertNil(book.rows["peer"]?.coveredAt)
    }

    func testManualEditsKeepHoldAndCountOverrideUntilPaymentChanges() throws {
        var held = entry("held", 10, card: "cash")
        held.enteredAt = time(11)
        held.delta = -123
        held.possibleDuplicate = true
        var book = Book(rows: [held, notice("bank", 15, balance: 500)],
                        cards: [.init(id: "cash", role: .automatic)])
        var edit = entry("held", 20, card: "cash")
        edit.categoryID = "food"
        try book.apply(.entry(edit), now: now)
        XCTAssertEqual(book.rows["held"]?.possibleDuplicate, true)
        XCTAssertEqual(book.rows["bank"]?.matchesEntry, false)
        XCTAssertEqual(book.preview, .remaining(500))
        XCTAssertTrue(book.warnings.isEmpty)

        try book.apply(.count("held", true), now: now)
        try book.apply(.entry(edit), now: now)
        XCTAssertEqual(book.rows["held"]?.countedByUser, true)
        try book.apply(.count("held", false), now: now)
        XCTAssertEqual(book.rows["held"]?.possibleDuplicate, true)

        edit.amount = 50
        try book.apply(.entry(edit), now: now)
        XCTAssertEqual(book.warnings, [.duplicate("held")])
        XCTAssertEqual(book.rows["held"]?.possibleDuplicate, false)
        XCTAssertEqual(book.rows["held"]?.countedByUser, false)
    }

    func testOverlappingWindowsReassignAcrossAmountDateDirectionAndDeletion() throws {
        var book = Book()
        var a = entry("a", 0, 456), b = entry("b", 1800, 456)
        try book.apply(.entry(b), now: now)
        try book.apply(.notice(notice("first", 3600, 456)), now: now)
        try book.apply(.notice(notice("second", 87_300, 456)), now: now)
        try book.apply(.entry(a), now: now)
        XCTAssertEqual(book.warnings, [.duplicate("second")])
        XCTAssertTrue(book.rows.values.filter { $0.notice != nil }.allSatisfy(\.matchesEntry))
        b.amount = 457
        try book.apply(.entry(b), now: now)
        XCTAssertEqual(book.rows["second"]?.possibleDuplicate, false)
        XCTAssertEqual(book.rows["first"]?.matchesEntry, true)
        b.amount = 456
        try book.apply(.entry(b), now: now)
        a.date = time(91_800)
        try book.apply(.entry(a), now: now)
        XCTAssertEqual(book.rows["second"]?.matchesEntry, true)
        a.direction = .incoming
        try book.apply(.entry(a), now: now)
        XCTAssertEqual(book.rows["first"]?.matchesEntry, true)
        XCTAssertEqual(book.rows["second"]?.possibleDuplicate, false)
        a.direction = .outgoing
        try book.apply(.entry(a), now: now)
        try book.apply(.delete("a"), now: now)
        XCTAssertEqual(book.rows["first"]?.matchesEntry, true)
        XCTAssertEqual(book.rows["second"]?.possibleDuplicate, false)
    }
}

extension PostingTests {
    func wallets(_ bank: Int64 = 1_000, cash: Int64 = 500) -> [Book.Card] {
        [.init(id: "bank", role: .automatic, typed: bank, updatedAt: time(0)),
         .init(id: "cash", role: .cash, typed: cash, updatedAt: time(0)),
         .init(id: "saving")]
    }

    func testReceiptPostsAtPaymentTimeOnBothCards() throws {
        let later = [notice("reading", 50, 7, .incoming, balance: 900)]
        var book = Book(rows: later, cards: wallets())
        var move = entry("move", 40, card: "cash")
        move.otherCard = "bank"
        try book.apply(.entry(move, atPayment: true), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 377)
        XCTAssertEqual(book.wallet("bank")?.amount, 900, "The later reading already has the money")
        move = entry("move", 60, card: "cash")
        move.otherCard = "bank"
        try book.apply(.entry(move, atPayment: true), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 377)
        XCTAssertEqual(book.wallet("bank")?.amount, 1_023)
        XCTAssertTrue(book.warnings.isEmpty)
    }

    func testCorrectedPaymentTimeCrossesTheReadingButOtherEditsKeepIt() throws {
        let cards: [Book.Card] = [.init(id: "cash", role: .cash, typed: 500, updatedAt: time(100))]
        var book = Book(cards: cards)
        try book.apply(.entry(entry("r", 120, 40, card: "cash"), atPayment: true), now: now)
        XCTAssertEqual(book.preview, .remaining(460))
        try book.apply(.entry(entry("r", 90, 40, card: "cash"), atPayment: true), now: now)
        XCTAssertEqual(book.preview, .remaining(500))
        XCTAssertEqual(book.wallet("cash")?.amount, 500)
        try book.apply(.entry(entry("r", 90, 70, card: "cash"), atPayment: true), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 500)
        try book.apply(.entry(entry("r", 130, 70, card: "cash"), atPayment: true), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 430)

        // Older versions posted a completed notice when it was saved. Keep that until its date changes.
        var old = entry("old", 90, 30, card: "cash")
        old.enteredAt = time(150)
        old.delta = -30
        book = Book(rows: [old], cards: cards)
        var edit = entry("old", 90, 30, card: "cash")
        edit.categoryID = "food"
        try book.apply(.entry(edit, atPayment: true), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 470)

        // An ordinary entry changes today's balance whatever date it carries.
        try book.apply(.entry(entry("hand", 10, 20, card: "cash")), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 450)
    }

    func testReceiptOlderThanTheDebtReadingIsNotOwedAgain() throws {
        for (at, owed) in [(90.0, Int64(500)), (110, 600)] {
            var book = Book(rows: [], cards: wallets(), creditBalances: ["visa": (typed: 500, date: time(100))])
            var row = entry("r", at, 100)
            row.creditID = "visa"
            row.creditKind = .card
            try book.apply(.entry(row, atPayment: true), now: now)
            XCTAssertEqual(book.preview, .owed(owed))
        }
    }

    func testUndoingOneCountedCopyLetsAnotherTakeItsPlace() throws {
        var book = Book(cards: wallets())
        try book.apply(.entry(entry("hand", 10, card: "cash")), now: now)
        try book.apply(.notice(notice("a", 12, balance: 877)), now: now)
        try book.apply(.count("a", true), now: now)
        try book.apply(.notice(notice("b", 13, balance: 877)), now: now)
        try book.apply(.delete("hand"), now: now)
        let before = book.rows.values.filter { !$0.possibleDuplicate }.count
        try book.apply(.count("a", false), now: now)
        XCTAssertLessThanOrEqual(book.rows.values.filter { !$0.possibleDuplicate }.count, before)
        XCTAssertEqual(book.rows["a"]?.countedByUser, false)
        XCTAssertEqual(book.rows.values.filter { !$0.possibleDuplicate }.count, 1)
    }

    func testMatchedBankReadingAndPartialDebitFallback() throws {
        var book = Book(cards: wallets(0))
        try book.apply(.entry(entry("income", 1, 100_000, .incoming, card: "bank")), now: time(1))
        try book.apply(.entry(entry("debit", 2, 80_000, card: "bank")), now: time(2))
        try book.apply(.delete("income"), now: now)
        try book.apply(.notice(notice("correction", 3, 80_000, balance: 500_000)), now: now)
        XCTAssertEqual(book.rows["correction"]?.matchesEntry, true)
        XCTAssertEqual(book.wallet("bank")?.amount, 500_000)
        try book.apply(.delete("correction"), now: now)
        XCTAssertEqual(book.wallet("bank")?.amount, 0)
        try book.apply(.delete("debit"), now: now)
        XCTAssertEqual(book.wallet("bank")?.amount, 0)

        book = Book(cards: wallets(30_000))
        let partial = entry("partial", 1, 50_000, card: "bank")
        try book.apply(.entry(partial), now: time(1))
        XCTAssertEqual(book.preview, .missing(20_000))
        XCTAssertEqual(book.rows["partial"]?.delta, -30_000)
        try book.apply(.entry(partial), now: time(2))
        XCTAssertEqual(book.preview, .remaining(0))
        XCTAssertTrue(book.warnings.isEmpty)
        try book.apply(.entry(entry("extra", 3, 100_000, .incoming, card: "bank")), now: time(3))
        try book.apply(.notice(notice("new", 4, 1, balance: 500_000)), now: now)
        try book.apply(.entry(partial), now: now)
        XCTAssertEqual(book.preview, .remaining(500_000))
        try book.apply(.delete("new"), now: now)
        XCTAssertEqual(book.rows["partial"]?.enteredAt, time(1))
        XCTAssertEqual(book.wallet("bank")?.amount, 100_000)
        try book.apply(.delete("extra"), now: now)
        try book.apply(.delete("partial"), now: now)
        XCTAssertEqual(book.wallet("bank")?.amount, 30_000)
    }

    func testOverrideNeverRevivesStaleBankBalance() throws {
        var book = Book()
        try book.apply(.entry(entry("manual", -120, 80_000)), now: now)
        try book.apply(.notice(notice("a", 0, 80_000, balance: 500_000)), now: now)
        try book.apply(.notice(notice("new", 300, 100_000, balance: 400_000)), now: now)
        try book.apply(.notice(notice("b", 540, 80_000, balance: 500_000)), now: now)
        XCTAssertEqual(book.rows["a"]?.matchesEntry, true)
        XCTAssertEqual(book.rows["b"]?.possibleDuplicate, true)
        XCTAssertEqual(book.bank?.amount, 400_000)
        try book.apply(.count("a", true), now: now)
        XCTAssertEqual(book.rows["a"]?.item.isCounted, true)
        XCTAssertEqual(book.rows["b"]?.matchesEntry, true)
        XCTAssertEqual(book.rows["b"]?.date, time(0))
        XCTAssertEqual(book.rows["b"]?.arrivedAt, time(540))
        XCTAssertEqual(book.bank?.amount, 400_000)
        try book.apply(.count("a", false), now: now)
        XCTAssertEqual(book.rows["a"]?.matchesEntry, true)
        try book.apply(.count("a", true), now: now)
        try book.apply(.delete("a"), now: now)
        XCTAssertEqual(book.rows["b"]?.date, time(0))
        try book.apply(.notice(notice("c", 1080, 80_000, balance: 500_000)), now: now)
        try book.apply(.delete("manual"), now: now)
        XCTAssertEqual(book.rows["b"]?.item.isCounted, true)
        XCTAssertEqual(book.rows["b"]?.group, book.rows["c"]?.group)
        XCTAssertEqual(book.rows["c"]?.possibleDuplicate, true)
        XCTAssertEqual(book.bank?.amount, 400_000)
    }

    func testCompletedNoticeActsAsManualAndWarningsAreRevalidated() throws {
        var book = Book(cards: wallets())
        var completed = entry("completed", 1200)
        completed.categoryID = "di-lai"
        try book.apply(.entry(completed), now: now)
        try book.apply(.notice(notice("a", 1201)), now: now)
        XCTAssertEqual(book.rows["completed"]?.item.isCounted, true)
        XCTAssertNil(book.rows["completed"]?.enteredAt)
        XCTAssertEqual(book.rows["a"]?.matchesEntry, true)
        let extra = entry("extra", 1202, card: "cash")
        var preview = book
        try preview.apply(.entry(extra), now: now)
        XCTAssertEqual(preview.warnings, [.duplicate("a")])
        var corrected = Book(rows: Array(book.rows.values), cards: wallets(cash: 100))
        try corrected.apply(.entry(extra), now: now)
        XCTAssertEqual(corrected.warnings, [.duplicate("a"), .notEnough("cash", 100)])
        XCTAssertNil(book.rows["extra"])
        try book.apply(.notice(notice("b", 1203)), now: now)
        XCTAssertEqual(book.rows["b"]?.item.isCounted, true)
        try book.apply(.count("a", true), now: now)
        XCTAssertEqual(book.rows["b"]?.matchesEntry, true)
        try book.apply(.delete("b"), now: now)
        XCTAssertEqual(book.rows["a"]?.item.isCounted, true)
        try book.apply(.delete("a"), now: now)

        try book.apply(.notice(notice("first", 0, balance: 900)), now: now)
        try book.apply(.notice(notice("last", 1080, balance: 900)), now: now)
        XCTAssertNotEqual(book.rows["last"]?.group, book.rows["first"]?.group)
        try book.apply(.notice(notice("middle", 540, balance: 900)), now: now)
        XCTAssertEqual(book.rows["middle"]?.arrivedAt, time(540))
        XCTAssertEqual(book.rows["last"]?.group, book.rows["first"]?.group)
        try book.apply(.delete("middle"), now: now)
        XCTAssertEqual(book.rows["last"]?.possibleDuplicate, true)
        try book.apply(.delete("first"), now: now)
        XCTAssertEqual(book.rows["last"]?.date, time(0))
        XCTAssertEqual(book.rows["last"]?.matchesEntry, true)
        try book.apply(.delete("completed"), now: now)
        XCTAssertEqual(book.rows["last"]?.item.isCounted, true)
        XCTAssertEqual(book.rows["last"]?.categoryID, "di-lai")
    }

    func testCoverageBothDirectionsEditCountDeleteAndInheritCategory() throws {
        for direction in [Direction.outgoing, .incoming] {
            let out = direction == .outgoing
            var book = Book(cards: wallets(out ? 1_000_000 : 800_000))
            try book.apply(.notice(notice("a", 1, 100_000, direction, balance: 900_000)), now: now)
            var draft = entry("entry", 2, 100_000, direction, card: "bank")
            draft.categoryID = out ? "di-lai" : nil
            try book.apply(.entry(draft), now: time(2))
            XCTAssertEqual(book.preview, .remaining(900_000))
            XCTAssertEqual(book.wallet("bank")?.amount, 900_000)
            draft.amount = 50_000
            try book.apply(.entry(draft), now: time(3))
            XCTAssertEqual(book.rows["a"]?.matchesEntry, false)
            XCTAssertEqual(book.wallet("bank")?.amount, out ? 850_000 : 950_000)
            draft.amount = 100_000
            try book.apply(.entry(draft), now: time(4))
            try book.apply(.count("a", true), now: now)
            XCTAssertEqual(book.wallet("bank")?.amount, out ? 800_000 : 1_000_000)
            try book.apply(.delete("a"), now: now)
            XCTAssertEqual(book.wallet("bank")?.amount, 900_000)
            try book.apply(.notice(notice("late", 10, 100_000, direction, balance: 900_000)), now: now)
            XCTAssertEqual(book.rows["late"]?.matchesEntry, true)
            try book.apply(.delete("entry"), now: now)
            XCTAssertEqual(book.rows["late"]?.categoryID, draft.categoryID)
            XCTAssertEqual(book.wallet("bank")?.amount, 900_000)
        }
    }

    func testPaymentInheritanceAndFrozenWallet() throws {
        var book = Book(cards: wallets(1_000_000))
        let payment = entry("payment", 3, 100_000, card: "bank")
        try book.apply(.entry(payment, payment: .init("loan", kind: .loan)), now: time(3))
        try book.apply(.notice(notice("late", 1, 100_000, balance: 900_000)), now: now)
        XCTAssertNil(book.rows["late"]?.creditID)
        XCTAssertEqual(book.rows["late"]?.matchesEntry, true)
        try book.apply(.delete("payment"), now: now)
        let inherited = try XCTUnwrap(book.rows["late"])
        XCTAssertEqual(inherited.creditID, "loan")
        XCTAssertEqual(inherited.creditAt, time(3))
        XCTAssertEqual(inherited.transfer, .payDebt)
        XCTAssertEqual(inherited.card, "bank")
        XCTAssertEqual(inherited.delta, -100_000)
        XCTAssertEqual(inherited.coveredAt, time(1))
        XCTAssertFalse(inherited.item.isCounted)
        XCTAssertEqual(book.wallet("bank")?.amount, 900_000)
        let movement = try XCTUnwrap(inherited.item.creditEntry(for: .loan, since: time(3)))
        XCTAssertEqual(movement.amount, -100_000)
        try book.apply(.link("late", .init("loan", kind: .loan)), now: now)
        XCTAssertEqual(book.rows["late"]?.creditAt, time(3))
        try book.apply(.link("late", nil), now: now)
        XCTAssertNil(book.rows["late"]?.creditAt)
        XCTAssertEqual(book.rows["late"]?.item.isCounted, true)

        let debit = entry("debit", 4, 100, card: "cash")
        try book.apply(.entry(debit), now: time(4))
        let frozen = Book.Card(id: "cash", typed: 500, updatedAt: time(0), selectable: false)
        book = Book(rows: Array(book.rows.values), cards: [frozen])
        try book.apply(.entry(debit), now: now)
        XCTAssertEqual(book.rows["debit"]?.card, "cash")
        XCTAssertEqual(book.rows["debit"]?.delta, -100)
        XCTAssertThrowsError(try book.apply(.entry(entry("debit", 4, 101, card: "cash")), now: now))
    }

    func testPurchaseDoesNotHideRepaymentAndPromotionKeepsCredit() throws {
        let balances: [String: (typed: Int64, date: Date)] = ["card": (0, time(0)), "other": (0, time(0))]
        var book = Book(cards: wallets(), creditBalances: balances)
        var buy = entry("buy", 1, 100_000)
        buy.creditKind = .card
        buy.creditID = "card"
        try book.apply(.entry(buy), now: time(1))
        XCTAssertEqual(book.preview, .owed(100_000))
        try book.apply(.notice(notice("first", 2, 100_000, balance: 800_000)), now: now)
        try book.apply(.link("first", .init("card", kind: .card)), now: now)
        try book.apply(.notice(notice("copy", 3, 100_000, balance: 800_000)), now: now)
        try book.apply(.entry(buy), now: now)
        XCTAssertTrue(book.warnings.isEmpty)
        XCTAssertEqual(book.preview, .owed(0))
        XCTAssertEqual(book.rows["first"]?.matchesEntry, false)
        XCTAssertEqual(book.rows["copy"]?.possibleDuplicate, true)
        try book.apply(.delete("first"), now: now)
        XCTAssertEqual(book.rows["copy"]?.creditID, "card")
        XCTAssertEqual(book.rows["copy"]?.transfer, .payDebt)
        buy.creditID = "other"
        try book.apply(.entry(buy), now: now)
        XCTAssertEqual(book.preview, .owed(100_000))
        let totals = CreditTotals(assets: 500, balances: balances.keys.map { id in
            let movements = book.rows.values.filter { $0.creditID == id }.compactMap {
                $0.item.creditEntry(for: .card, since: $0.creditAt ?? $0.date)?.amount
            }
            return (.card, Portfolio.total(movements))
        })
        XCTAssertEqual(totals.debts, 100_000)
        XCTAssertEqual(totals.overpaid, 100_000)
        XCTAssertEqual(totals.net, totals.assets)
        try book.apply(.removeCredit("card"), now: now)
        XCTAssertNil(book.rows["copy"]?.creditID)
        XCTAssertEqual(book.rows["copy"]?.transfer, .payDebt)

        try book.apply(.notice(notice("lent", 5, 600)), now: now)
        var opening = entry("opening", 6, 600, card: "cash")
        opening.isOpening = true
        try book.apply(.entry(opening, payment: .init("loan", kind: .lent)), now: now)
        XCTAssertEqual(book.warnings, [.duplicate("lent"), .notEnough("cash", 500)])
        XCTAssertEqual(book.rows["lent"]?.matchesEntry, true)
        XCTAssertEqual(book.rows["opening"]?.transfer, .lend)
        let saved = try XCTUnwrap(book.rows["opening"])
        let movement = try XCTUnwrap(saved.item.creditEntry(for: .lent, since: now, isOpening: saved.isOpening))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let day = calendar.component(.day, from: now)
        let terms = CreditTerms(kind: .lent, schedule: .monthly(dueDay: day, statementDay: nil), installment: 100)
        let status = Credit.status(typed: 0, typedAt: time(0), createdAt: time(0), terms: terms,
                                   entries: [movement], settledStatement: nil, now: now, calendar: calendar)
        XCTAssertEqual(status.state, .toPay(amount: 100, daysLeft: 0))
    }
}

extension PostingTests {
    func testLegacyFlagsStableTiesAndBoundaries() throws {
        var legacy = notice("legacy", 1080, balance: 900)
        legacy.possibleDuplicate = true
        let original = notice("original", 0, balance: 900)
        let other = notice("other", 900, balance: 900, body: "Other")
        var book = Book(rows: [legacy, original, other])
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows["legacy"]?.group, book.rows["original"]?.group)
        XCTAssertNotEqual(book.rows["other"]?.group, book.rows["legacy"]?.group)
        for seconds in [-601.0, -600, 600, 601] {
            let copy = notice("copy", seconds, balance: 900)
            book = Book(rows: [original, copy])
            try book.apply(.rebuild, now: now)
            XCTAssertEqual(book.rows.values.contains(where: { $0.possibleDuplicate }), abs(seconds) <= 600)
        }
        for seconds in [-86_401.0, -86_400, 86_400, 86_401] {
            var a = notice("a", 0), b = notice("b", 0)
            a.syncID = "2"
            b.syncID = "1"
            for pair in [[a, b], [b, a]] {
                book = Book(rows: pair)
                try book.apply(.entry(entry("typed", seconds)), now: now)
                XCTAssertEqual(book.rows["a"]?.matchesEntry, false)
                XCTAssertEqual(book.rows["b"]?.matchesEntry, abs(seconds) <= 86_400)
                XCTAssertEqual(book.warnings, abs(seconds) <= 86_400 ? [.duplicate("b")] : [])
            }
        }
    }

    func testProfilesAndOneRetryPerNewTemplate() {
        let source = BankSource.momo.profile
        XCTAssertFalse(source.carriesBalance)
        XCTAssertFalse(source.feedsAutomatic)
        XCTAssertEqual(source.wallet, .cash)
        XCTAssertEqual(source.mayRepeat, .techcombank)
        XCTAssertEqual(source.templateVersion, 2)
        XCTAssertTrue(source.shouldRetry(version: nil, missingTemplate: true))
        XCTAssertTrue(source.shouldRetry(version: 0, missingTemplate: true))
        XCTAssertTrue(source.shouldRetry(version: 1, missingTemplate: true))
        XCTAssertFalse(source.shouldRetry(version: 2, missingTemplate: true))
        XCTAssertFalse(source.shouldRetry(version: 1, missingTemplate: false))
        XCTAssertFalse(source.shouldRetry(version: 0, missingTemplate: false))
        let input = BankNotice(source: .momo, title: "+ VND 123", subtitle: "", body: "", receivedAt: now)
        guard case .needsReview(.noTemplate) = BankParser.parse(input) else { return XCTFail("Unexpected parser") }
        let bank = BankSource.techcombank.profile
        XCTAssertTrue(bank.feedsAutomatic)
        XCTAssertTrue(bank.carriesBalance)
        XCTAssertTrue(bank.shouldRetry(version: nil, missingTemplate: true))
        XCTAssertTrue(bank.shouldRetry(version: 0, missingTemplate: true))
        XCTAssertFalse(bank.shouldRetry(version: bank.templateVersion, missingTemplate: true))
        XCTAssertFalse(bank.shouldRetry(version: 0, missingTemplate: false))
    }

    private func parsed(_ id: String, _ seconds: Double, _ source: BankSource, _ title: String, _ body: String) throws -> Row {
        let input = BankNotice(source: source, title: title, subtitle: "", body: body, receivedAt: time(seconds))
        guard case let .parsed(tx) = BankParser.parse(input) else { throw Book.Failure.unavailable }
        var row = Row(id: id, date: input.receivedAt, amount: tx.amount, direction: tx.direction)
        row.syncID = "sync-" + id
        row.notice = input
        row.arrivedAt = input.receivedAt
        row.balance = tx.balance
        row.account = tx.accountLast4
        return row
    }

    func testPicturePreviewCountsOnlyEffectivePostingsAfterTheAnchor() throws {
        let card = Book.Card(id: "cash", role: .cash, typed: 120_000, updatedAt: time(20))
        var book = Book(cards: [card])
        try book.apply(.notices([notice("before", 10, 7_000, source: .momo),
                                 notice("at", 20, 8_000, source: .momo),
                                 notice("after", 21, 9_000, source: .momo)]), now: now)
        let wallet = try XCTUnwrap(book.wallet("cash"))
        XCTAssertEqual(wallet.anchor, time(20))
        XCTAssertEqual(wallet.updatedAt, time(21))
        XCTAssertEqual(wallet.entryCount, 1)
        XCTAssertEqual(wallet.amount, 111_000)
    }

    func testSameFundAndAmountButDifferentPayerNeedsReviewOnThePage() throws {
        let body = "Giao dịch thanh toán 26.000 ₫ bằng quỹ Dã ngoại thành công."
        let title = " đã thanh toán dịch vụ bằng tiền Quỹ"
        let push = try parsed("push", 10, .momo, "Mây" + title, body)
        let other = try parsed("scan", 20, .momo, "Gió" + title, body)
        let matches = Book(rows: [push]).moMoMatches(in: [other])
        XCTAssertTrue(matches.existing.isEmpty)
        XCTAssertEqual(matches.possible, ["scan"])
    }

    func testSharedFundPaymentRetriedAfterTypingTheWalletBalance() throws {
        let title = "Mây D'Xanh-Lá đã thanh toán dịch vụ bằng tiền Quỹ"
        for currency in [" ₫", "đ", "  VND"] {
            let body = "Giao dịch thanh toán 154.000\(currency) bằng quỹ Trăng & Sao (2) thành công."
            let row = try parsed("fund", 20, .momo, title, body)
            guard let input = row.notice, case .parsed(let payment) = BankParser.parse(input) else {
                return XCTFail("Missing fund payment")
            }
            XCTAssertEqual(payment.description, "Mây D'Xanh-Lá, quỹ Trăng & Sao (2)")
            XCTAssertNil(payment.walletEvent)
            XCTAssertEqual(payment.direction, .outgoing)
            XCTAssertEqual(payment.amount, 154_000)
            for anchor in [10.0, 30] {
                var book = Book(cards: [.init(id: "wallet", role: .cash, typed: 400_000, updatedAt: time(anchor))])
                try book.apply(.notices([row]), now: now)
                XCTAssertEqual(book.rows["fund"]?.enteredAt, time(20))
                XCTAssertEqual(book.rows["fund"]?.card, "wallet")
                XCTAssertEqual(totals(book).outgoing, 154_000)
                XCTAssertEqual(book.wallet("wallet")?.amount, anchor == 10 ? 246_000 : 400_000)
            }
        }
        for ending in ["Mây 12.000đ thành công", "Mây, phí 500 đồng thành công", "Mây 12.000 ₫ thành công", "Mây 20 VND thành công",
                       "Mây bị từ chối", "Mây không thành công", "Mây đang xử lý", "Mây đang chờ thành công"] {
            let body = "Giao dịch thanh toán 154.000 ₫ bằng quỹ \(ending)."
            XCTAssertThrowsError(try parsed("fund", 20, .momo, title, body))
        }
    }

    private func debit(_ id: String = "debit", _ seconds: Double = 10,
                       memo: String = "NAP VI MOMO 000000000000 50000 VND 26/12/2026 10:52:00") throws -> Row {
        try parsed(id, seconds, .techcombank, "- VND 50,000", "TK: 000000001234\nSố dư: VND 950,000\n" + memo)
    }

    private func topUp(_ id: String = "topUp", _ seconds: Double = 20) throws -> Row {
        try parsed(id, seconds, .momo, "Nạp tiền thành công",
                   "Quý Khách đã nạp thành công số tiền 50.000 ₫ từ Ngân hàng Techcombank vào Ví MoMo.")
    }

    private func totals(_ book: Book) -> PeriodTotals {
        Ledger.summary(book.rows.values.map(\.item), month: time(10), calendar: Calendar(identifier: .gregorian))
    }

    func testBankTopUpAloneNeedsASelectableWalletAndOutgoingMemo() throws {
        let bank = Book.Card(id: "bank", role: .automatic)
        let blocked = Book.Card(id: "blocked", role: .cash, selectable: false)
        for cards in [[bank], [bank, blocked], [Book.Card]()] {
            var book = Book(cards: cards)
            try book.apply(.notice(debit()), now: now)
            XCTAssertEqual(book.rows["debit"]?.item.isCounted, true)
            XCTAssertNil(book.rows["debit"]?.otherCard)
            try book.apply(.notice(topUp()), now: now)
            XCTAssertEqual(book.rows["topUp"]?.possibleDuplicate, true)
            XCTAssertNil(book.rows["topUp"]?.card)
            XCTAssertNil(book.rows["debit"]?.joinID)
        }
        for row in [try debit(memo: "khác NAP VI MOMO"), try debit(memo: "NAP VI MOMOX"),
                    try parsed("credit", 10, .techcombank, "+ VND 50,000", "NAP VI MOMO")] {
            var book = Book(cards: wallets())
            try book.apply(.notice(row), now: now)
            XCTAssertNil(book.rows[row.id]?.transfer)
        }
        var book = Book(cards: wallets())
        try book.apply(.notice(debit()), now: now)
        XCTAssertEqual(book.rows["debit"]?.transfer, .betweenCards)
        XCTAssertEqual(book.rows["debit"]?.otherCard, "cash")
        XCTAssertNil(book.rows["debit"]?.joinID)
        XCTAssertEqual(book.wallet("cash")?.amount, 50_500)
        XCTAssertEqual(book.wallet("bank")?.amount, 950_000)
        XCTAssertFalse(totals(book).hasCountedItems)
    }

    private func received(_ message: String) throws -> Row {
        try parsed("received", 20, .momo, "Nhận tiền chuyển khoản từ VND-TGTT-NGUYEN VAN A",
                   "Số tiền 50.000 ₫, kèm lời nhắn: \"\(message)\".")
    }

    private func sent(to bank: String) throws -> Row {
        try parsed("sent", 20, .momo, "Chuyển tiền thành công",
                   "Bạn đã chuyển thành công số tiền 50.000 đ đến NGUYEN VAN A (\(bank)), số tài khoản ***1234.")
    }

    private func purchase() throws -> Row {
        try parsed("shop", 20, .momo, "Thanh toán Techcombank thành công",
                   "Bạn đã thực hiện thanh toán thành công cho Techcombank với số tiền 50.000đ. Nhấn để kiểm tra giao dịch ngay bạn nhé.")
    }

    private var cards: [Book.Card] { wallets(500_000, cash: 200_000) }

    private func bank(_ id: String, _ at: Double,
                      _ memo: String = "NAP VI MOMO 000000000000 50000 VND 26/12/2026 10:52:00",
                      incoming: Bool = false) throws -> Row {
        try parsed(id, at, .techcombank, incoming ? "+ VND 50,000" : "- VND 50,000",
                   "TK: 000000000000\nSố dư: VND 450,000\n" + memo)
    }

    private func fromFriend(_ id: String, _ at: Double) throws -> Row {
        try bank(id, at, "\(Int(at))-0000000000-X chuyen tien qua MoMo", incoming: true)
    }

    private func posted(_ rows: [Row]) throws -> Book {
        var book = Book(cards: cards)
        for r in rows { try book.apply(.notice(r), now: now) }
        try book.apply(.rebuild, now: now)
        let rebuilt = book.rows
        try book.apply(.rebuild, now: now)
        XCTAssertTrue(book.rows == rebuilt)
        return book
    }

    func testDifferentDestinationCannotHideIncomeAndExpense() throws {
        let book = try posted([fromFriend("credit", 10), sent(to: "Techcombank")])
        XCTAssertEqual(book.rows.values.filter { $0.item.isCounted }.count, 2)
    }

    func testAutomaticJoinCannotTeachFriendAsOwner() throws {
        let a = try sent(to: "Techcombank"), b = try fromFriend("credit", 10), c = try fromFriend("next", 900)
        for order in [[a,b,c], [a,c,b], [b,a,c], [b,c,a], [c,a,b], [c,b,a]] {
            let book = try posted(order)
            XCTAssertEqual(book.rows["next"]?.item.isCounted, true)
            XCTAssertEqual(book.wallet("cash")?.amount, 150_000)
            XCTAssertEqual(totals(book).incoming, 100_000)
            XCTAssertEqual(totals(book).outgoing, 50_000)
        }
    }

    func testReferenceInsideMessageIsNotProofOfWalletOwnership() throws {
        let receipt = try parsed("receipt", 20, .momo, "Nhận tiền chuyển khoản từ VND-TGTT-X",
            "Số tiền 50.000 ₫, kèm lời nhắn: \"Quà FT00000000000000\".")
        let purchase = try bank("purchase", 10, "Mua hàng")
        for order in [[purchase, receipt], [receipt, purchase]] {
            let book = try posted(order)
            XCTAssertEqual(book.rows.values.filter { $0.item.isCounted }.count, 2)
            XCTAssertEqual(book.suggestions(for: "receipt"), ["purchase"])
        }
    }

    func testLateTopUpCannotCreditCashTwice() throws {
        let a = try bank("debit", 10), b = try topUp("topUp", 611)
        for order in [[a, b], [b, a]] {
            let book = try posted(order)
            XCTAssertEqual(book.wallet("cash")?.amount, 250_000)
        }
    }

    func testTopUpAndUnrelatedPurchaseAcrossAllOrders() throws {
        let a = try bank("debit", 10), b = try bank("purchase", 15, "Mua hàng"), c = try topUp()
        for order in [[a,b,c], [b,a,c], [a,c,b], [c,a,b], [b,c,a], [c,b,a]] {
            let book = try posted(order)
            XCTAssertEqual(book.wallet("cash")?.amount, 250_000)
            XCTAssertEqual(book.rows["purchase"]?.item.isCounted, true)
            XCTAssertEqual(book.rows["topUp"]?.item.isCounted, false)
        }
    }

    func testCashAnchorBetweenNoticesDoesNotRecreditIncludedTopUp() throws {
        let first = try posted([bank("debit", 10)])
        XCTAssertEqual(first.wallet("cash")?.amount, 250_000)
        let updated = Book.Card(id: "cash", role: .cash, typed: 250_000, updatedAt: time(15))
        var book = Book(rows: Array(first.rows.values), cards: [cards[0], updated])
        try book.apply(.notice(topUp()), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 250_000)
        try book.apply(.join("topUp", "debit"), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 250_000)
        try book.apply(.delete("debit"), now: now)
        XCTAssertEqual(book.rows["topUp"]?.possibleDuplicate, true)
        XCTAssertEqual(book.wallet("cash")?.amount, 250_000)
    }

    func testUndoSurvivesEarlierCopyOfSameBankAlert() throws {
        var book = try posted([bank("original", 20)])
        try book.apply(.unmark("original"), now: now)
        try book.apply(.notice(bank("earlier", 10)), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 200_000)
        XCTAssertEqual(book.rows.values.filter { $0.item.isCounted }.count, 1)
    }

    func testUndoSurvivesPromotionAfterDeletion() throws {
        var book = try posted([bank("original", 10), bank("copy", 15)])
        try book.apply(.unmark("original"), now: now)
        try book.apply(.delete("original"), now: now)
        try book.apply(.notice(topUp()), now: now)
        XCTAssertNil(book.rows["copy"]?.joinID)
        try book.apply(.notice(bank("earlier", 5)), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 200_000)
        XCTAssertTrue(book.rows.values.allSatisfy { $0.transfer == nil })
    }

    func testLegacyUndoCannotBeRejoinedByTemplateRetry() throws {
        var book = try posted([bank("original", 10)])
        try book.apply(.unmark("original"), now: now)
        var legacy = try XCTUnwrap(book.rows["original"])
        legacy.otherEnteredAt = nil  // Parent device clears this on undo.
        book = Book(rows: [legacy], cards: cards)
        try book.apply(.rebuild, now: now)
        try book.apply(.notice(topUp()), now: now)
        XCTAssertNil(book.rows["original"]?.joinID)
    }

    func testTypedMoveAfterBankTopUpCannotSilentlyDoubleCredit() throws {
        var book = try posted([bank("debit", 10)])
        var move = Row(id: "typed", date: time(15), amount: 50_000, direction: .outgoing)
        move.card = "bank"
        move.otherCard = "cash"
        try book.apply(.entry(move), now: now)
        XCTAssertTrue(book.warnings.contains(.duplicate("debit")))
    }

    func testUnrelatedBankPurchaseCannotCancelCreditRepayment() throws {
        for before in [true, false] {
            var book = try posted([sent(to: "Techcombank")])
            let link = Book.Change.link("sent", Book.Link("loan", kind: .loan))
            if before { try book.apply(link, now: now) }
            try book.apply(.notice(bank("purchase", 10, "Mua hàng")), now: now)
            if !before { try book.apply(link, now: now) }
            XCTAssertNotNil(book.rows["sent"]?.item.creditEntry(for: .loan, since: time(20)))
            XCTAssertEqual(book.wallet("cash")?.amount, 150_000)
        }
    }

    func testControlLowBalanceBlocksManualMarkOnly() throws {
        let low = Book.Card(id: "cash", role: .cash, typed: 50_000, updatedAt: time(0))
        var book = Book(cards: [cards[0], low])
        try book.apply(.notice(fromFriend("approved", 10)), now: now)
        try book.apply(.mark("approved", other: "cash"), now: now)
        book = Book(rows: Array(book.rows.values), cards: [cards[0], low], confirmedSenders: ["0000000000"])
        try book.apply(.notice(fromFriend("later", 900)), now: now)
        XCTAssertEqual(book.wallet("cash")?.isNegative, true)
        try book.apply(.unmark("later"), now: now)
        XCTAssertThrowsError(try book.apply(.mark("later", other: "cash"), now: now))
    }

    func testIndependentDevicePostingsCannotDoubleCreditOnRebuild() throws {
        let phone = try posted([bank("debit", 10)])
        let tablet = try posted([topUp()])
        var merged = Book(rows: Array(phone.rows.values) + Array(tablet.rows.values), cards: cards)
        try merged.apply(.rebuild, now: now)
        XCTAssertEqual(merged.wallet("cash")?.amount, 250_000)
    }

    func testCategoryAppliedBetweenNoticesCannotProduceTwoWalletCredits() throws {
        var first = try posted([topUp()])
        var categorized = try XCTUnwrap(first.rows["topUp"])
        categorized.categoryID = "income"
        first = Book(rows: [categorized], cards: cards)
        try first.apply(.notice(bank("debit", 10)), now: now)
        XCTAssertEqual(first.wallet("cash")?.amount, 250_000)
        XCTAssertEqual(first.rows["topUp"]?.item.categoryID, "income")
    }

    func testAutoMarkedSuccessorCannotKeepTeachingAfterOriginalUndo() throws {
        var book = try posted([fromFriend("first", 10)])
        try book.apply(.mark("first", other: "cash"), now: now)
        book = Book(rows: Array(book.rows.values), cards: cards, confirmedSenders: ["0000000000"])
        try book.apply(.notice(fromFriend("second", 20)), now: now)
        XCTAssertEqual(book.rows["second"]?.otherCard, "cash")
        try book.apply(.unmark("first"), now: now)
        book = Book(rows: Array(book.rows.values), cards: cards)
        try book.apply(.rebuild, now: now)
        try book.apply(.notice(fromFriend("third", 30)), now: now)
        XCTAssertEqual(book.rows["third"]?.item.isCounted, true)
    }

    func testControlCountOverrideAndReplayKeepExplicitChoice() throws {
        var book = try posted([bank("purchase", 10, "Mua hàng"), sent(to: "Techcombank")])
        XCTAssertEqual(book.rows["sent"]?.possibleDuplicate, true)
        try book.apply(.count("sent", true), now: now)
        try book.apply(.notice(sent(to: "Techcombank")), now: now)
        try book.apply(.notice(fromFriend("friend", 30)), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows["sent"]?.countedByUser, true)
        XCTAssertEqual(book.rows.values.filter { $0.item.isCounted }.count, 3)
    }

    func testControlHandCompletedIncomingStillMatchesBank() throws {
        var book = Book(cards: cards)
        let completed = Row(id: "typed", date: time(10), amount: 50_000, direction: .incoming)
        try book.apply(.entry(completed), now: now)
        try book.apply(.notice(bank("credit", 20, "Quà", incoming: true)), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.rows["credit"]?.matchesEntry, true)
        XCTAssertEqual(book.rows.values.filter { $0.item.isCounted }.count, 1)
    }

    func testWeakEvidenceLeavesTheSuggestionAndSameDirectionStillCountsOnce() throws {
        let credit = try parsed("credit", 10, .techcombank, "+ VND 50,000", "")
        let plain = try debit(memo: "Thanh toán")
        for (a, b) in [(credit, try sent(to: "Bank B")), (credit, try purchase()),
                       (plain, try received("Techcombank")), (plain, try received("GIFT00000000000000"))] {
            var book = Book(cards: wallets())
            try book.apply(.notice(a), now: now)
            try book.apply(.notice(b), now: now)
            XCTAssertEqual(book.suggestions(for: a.id), [b.id])
            XCTAssertEqual(totals(book).incoming, 50_000)
            XCTAssertEqual(totals(book).outgoing, 50_000)
        }
        let shop = try purchase()
        for order in [[plain, shop], [shop, plain]] {
            var book = Book(cards: wallets())
            for row in order { try book.apply(.notice(row), now: now) }
            XCTAssertEqual(book.rows["shop"]?.possibleDuplicate, true)
            XCTAssertEqual(totals(book).outgoing, 50_000)
            XCTAssertEqual(book.wallet("cash")?.amount, 500)
            XCTAssertEqual(book.wallet("bank")?.amount, 950_000)
        }
    }

    func testCategoryCreditCountAndManualMatchesBlockAutomaticMoves() throws {
        let bank = try debit(memo: "A")
        let cash = try received("Quà")
        for (row, peer) in [(bank, cash), (cash, bank)] {
            var category = row
            category.categoryID = "test"
            var legacy = row
            legacy.categoryName = "Đã chọn"
            var credit = row
            credit.creditID = "credit"
            credit.creditKind = .loan
            var counted = row
            counted.countedByUser = true
            for protected in [category, legacy, credit, counted] {
                for order in [[protected, peer], [peer, protected]] {
                    var book = Book(cards: wallets())
                    for value in order { try book.apply(.notice(value), now: now) }
                    XCTAssertTrue(book.rows.values.allSatisfy { $0.transfer == nil })
                }
            }
            let manual = entry("entry", 5, 50_000, row.direction)
            for order in [[row, peer], [peer, row]] {
                var book = Book(rows: [manual], cards: wallets())
                for value in order { try book.apply(.notice(value), now: now) }
                XCTAssertEqual(book.rows[row.id]?.matchesEntry, true)
                XCTAssertNil(book.rows[peer.id]?.joinID)
            }
        }
        var book = Book(rows: [entry("entry", 5, 50_000)], cards: wallets())
        try book.apply(.notice(debit()), now: now)
        XCTAssertEqual(book.rows["debit"]?.matchesEntry, true)
        XCTAssertNil(book.rows["debit"]?.transfer)
        XCTAssertEqual(book.wallet("cash")?.amount, 500)
    }

    func testHoldingTopUpDoesNotAlterBankReadingsOrHideAGap() throws {
        func gaps(_ book: Book) -> [MissingNotices.Gap] {
            let readings = book.rows.values.compactMap { row -> MissingNotices.Reading? in
                guard let reading = row.reading else { return nil }
                return .init(id: row.id, date: reading.date, amount: row.direction == .incoming ? row.amount : -row.amount,
                             balance: reading.balance, isRepeat: false)
            }
            return MissingNotices.gaps(account: "1234", readings: readings)
        }
        let earlier = try parsed("previous", 1, .techcombank, "+ VND 1,000", "TK: 000000001234\nSố dư: VND 1,010,000")
        var book = Book(cards: wallets())
        try book.apply(.notice(earlier), now: now)
        try book.apply(.notice(debit()), now: now)
        let before = gaps(book)
        XCTAssertEqual(before.map(\.difference), [-10_000])
        let reading = book.bank
        try book.apply(.notice(topUp()), now: now)
        XCTAssertEqual(gaps(book), before)
        XCTAssertNil(book.rows["topUp"]?.reading)
        XCTAssertEqual(book.bank, reading)
        XCTAssertEqual(book.rows["debit"]?.reading?.account, "1234")
    }

    func testRepeatedBankAlertDoesNotPostASecondTopUp() throws {
        var book = Book(cards: wallets())
        try book.apply(.notice(debit()), now: now)
        try book.apply(.notice(debit("copy", 11)), now: now)
        XCTAssertEqual(book.rows["copy"]?.possibleDuplicate, true)
        XCTAssertEqual(book.wallet("cash")?.amount, 50_500)
        try book.apply(.notice(topUp()), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertNil(book.rows["debit"]?.joinID)
        XCTAssertNil(book.rows["copy"]?.joinID)
        XCTAssertFalse(totals(book).hasCountedItems)
        XCTAssertEqual(book.wallet("cash")?.amount, 50_500)
        try book.apply(.unmark("debit"), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.suggestions(for: "debit"), ["topUp"])
        XCTAssertEqual(totals(book).incoming, 0)
        XCTAssertEqual(totals(book).outgoing, 50_000)
    }

    func testEqualBankCreditDoesNotHideMoMoReceiptInAnyDeliveryOrder() throws {
        let credit = try parsed("credit", 10, .techcombank, "+ VND 50,000", "Số dư: VND 1,000,000")
        let bank = try debit("bank", 190, memo: "NGUYEN VAN A chuyen tien. Ma tham chieu 000000")
        let cash = try parsed("cash", 195, .momo, "Nhận tiền chuyển khoản từ VND-TGTT-NGUYEN VAN A",
                              "Số tiền 50.000 ₫, kèm lời nhắn: \"NGUYEN VAN A chuyen tien FT00000000000000\".")
        var first: [String: Row]?
        for order in [[credit, bank, cash], [credit, cash, bank], [bank, credit, cash],
                      [bank, cash, credit], [cash, bank, credit], [cash, credit, bank]] {
            var book = Book(cards: wallets())
            for row in order { try book.apply(.notice(row), now: now) }
            try book.apply(.rebuild, now: now)
            XCTAssertNil(book.rows["bank"]?.joinID)
            XCTAssertNil(book.rows["cash"]?.joinID)
            XCTAssertEqual(book.suggestions(for: "cash"), ["bank"])
            XCTAssertEqual(book.rows["credit"]?.item.isCounted, true)
            XCTAssertEqual(totals(book).incoming, 100_000)
            XCTAssertEqual(totals(book).outgoing, 50_000)
            XCTAssertEqual(book.wallet("bank")?.amount, 950_000)
            XCTAssertEqual(book.wallet("cash")?.amount, 50_500)
            if let first { XCTAssertEqual(book.rows, first) }
            first = book.rows
        }
    }

    private func fromMoMo(_ id: String, _ seconds: Double, phone: String = "0900000001",
                          name: String = "NGUYEN VAN A", amount: String = "50,000") throws -> Row {
        try parsed(id, seconds, .techcombank, "+ VND " + amount,
                   "TK: 000000001234\nSố dư: VND 1,050,000\n\(100_000_000_000 + Int(seconds))-\(phone)-\(name) chuyen tien qua MoMo")
    }

    func testOnlyConfirmedSenderPhoneMarksLaterCredits() throws {
        var book = Book(cards: wallets(cash: 200_000))
        try book.apply(.notice(fromMoMo("first", 10)), now: now)
        XCTAssertEqual(book.rows["first"]?.item.isCounted, true)
        try book.apply(.mark("first", other: "cash"), now: now)
        book = Book(rows: Array(book.rows.values), cards: cards, confirmedSenders: ["0900000001"])
        try book.apply(.notice(fromMoMo("friend", 20, phone: "0900000002")), now: now)
        XCTAssertEqual(book.rows["friend"]?.item.isCounted, true)
        try book.apply(.notice(fromMoMo("own", 30, name: "B", amount: "30,000")), now: now)
        XCTAssertEqual(book.rows["own"]?.transfer, .betweenCards)
        XCTAssertEqual(book.rows["own"]?.otherCard, "cash")
        XCTAssertNil(book.rows["own"]?.joinID)
        XCTAssertEqual(book.wallet("cash")?.amount, 120_000)
        XCTAssertEqual(totals(book).incoming, 50_000)
        XCTAssertEqual(totals(book).outgoing, 0)
    }

    func testPhoneMustBeInTheExactMoMoSenderField() throws {
        var book = Book(cards: wallets(cash: 500_000))
        try book.apply(.notice(fromMoMo("first", 10)), now: now)
        try book.apply(.mark("first", other: "cash"), now: now)
        book = Book(rows: Array(book.rows.values), cards: wallets(cash: 500_000), confirmedSenders: ["0900000001"])
        for (i, memo) in [
            "100000000002-0900000002-0900000001 chuyen tien qua MoMo",
            "100000000002-09000000010-B chuyen tien qua MoMo",
            "100000000002-0900000001 -B chuyen tien qua MoMo",
            "100000000002-090 000 0001-B chuyen tien qua MoMo",
            "100000000002-0900000001-B chuyen tien",
            "Ghi chu 100000000002-0900000001-B chuyen tien qua MoMo",
            "100000000002-0900000001-B chuyen tien qua MoMo them"
        ].enumerated() {
            let row = try parsed("other-\(i)", 20, .techcombank, "+ VND 10,000", memo)
            try book.apply(.notice(row), now: now)
            XCTAssertEqual(book.rows[row.id]?.item.isCounted, true)
        }
        XCTAssertEqual(book.wallet("cash")?.amount, 450_000)
    }

    func testKnownPhoneDoesNotOverrideClassificationOrManualMatch() throws {
        var book = Book(cards: wallets(cash: 500_000))
        try book.apply(.notice(fromMoMo("first", 10)), now: now)
        try book.apply(.mark("first", other: "cash"), now: now)
        book = Book(rows: Array(book.rows.values), cards: wallets(cash: 500_000), confirmedSenders: ["0900000001"])
        var category = try fromMoMo("category", 20)
        category.categoryID = "test"
        var credit = try fromMoMo("credit", 30)
        credit.creditID = "credit"
        credit.creditKind = .loan
        var counted = try fromMoMo("counted", 40)
        counted.countedByUser = true
        for row in [category, credit, counted] {
            try book.apply(.notice(row), now: now)
            XCTAssertNil(book.rows[row.id]?.transfer)
        }
        try book.apply(.entry(entry("typed", 50, 20_000, .incoming)), now: now)
        try book.apply(.notice(fromMoMo("matched", 60, amount: "20,000")), now: now)
        XCTAssertEqual(book.rows["matched"]?.matchesEntry, true)
        XCTAssertNil(book.rows["matched"]?.transfer)
        XCTAssertEqual(book.wallet("cash")?.amount, 450_000)
    }

    func testKnownPhoneStillMovesWhenTheWalletIsRecordedTooLow() throws {
        var book = Book(cards: wallets(cash: 100_000))
        try book.apply(.notice(fromMoMo("first", 1, amount: "40,000")), now: now)
        try book.apply(.mark("first", other: "cash"), now: now)
        book = Book(rows: Array(book.rows.values), cards: wallets(cash: 100_000), confirmedSenders: ["0900000001"])
        try book.apply(.notice(fromMoMo("large", 30, amount: "70,000")), now: now)
        XCTAssertEqual(book.rows["large"]?.transfer, .betweenCards)
        XCTAssertEqual(book.rows["large"]?.item.isCounted, false)
        XCTAssertEqual(book.wallet("cash")?.amount, 0)
        XCTAssertEqual(book.wallet("cash")?.isNegative, true)
        try book.apply(.unmark("large"), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 60_000)
        XCTAssertThrowsError(try book.apply(.mark("large", other: "cash"), now: now)) { error in
            guard case Book.Failure.insufficientFunds = error else { return XCTFail() }
        }
    }

    func testUndoReachesAnotherDeviceThroughSyncAndSurvivesRebuild() throws {
        func record(_ row: Row) -> SyncRecord {
            SyncRecord(kind: .notice, id: row.id, fields: [
                "transferKind": row.transfer.map { .string($0.rawValue) } ?? .null,
                "otherCard": row.otherCard.map(SyncValue.string) ?? .null,
                "otherEnteredAt": row.otherEnteredAt.map(SyncValue.date) ?? .null
            ])
        }
        let cards = wallets(cash: 200_000)
        var phone = Book(cards: cards)
        try phone.apply(.notice(fromMoMo("first", 1, amount: "40,000")), now: now)
        try phone.apply(.mark("first", other: "cash"), now: now)
        phone = Book(rows: Array(phone.rows.values), cards: cards, confirmedSenders: ["0900000001"])
        try phone.apply(.notice(fromMoMo("second", 10)), now: now)
        let first = try XCTUnwrap(phone.rows["first"])
        var second = try XCTUnwrap(phone.rows["second"])
        let wallet = SyncRecord(kind: .asset, id: "cash", fields: ["walletRole": .string("cash")])
        let base = [wallet, record(first), record(second)]
        try phone.apply(.unmark("second"), now: now)
        let undone = try XCTUnwrap(phone.rows["second"])
        let push = try SyncMerge(base: base, local: [wallet, record(first), record(undone)], remote: [])
        let wire = try push.upload.map { try SyncChange(decoding: $0.encoded()) }
        let pull = try SyncMerge(base: base, local: Array(base.reversed()), remote: wire)
        XCTAssertEqual(pull.apply.count, 1)
        let fields = try XCTUnwrap(pull.apply.first?.record?.fields)
        XCTAssertEqual(fields["otherCard"], .null)
        XCTAssertEqual(fields["transferKind"], .null)
        second.otherCard = nil
        second.transfer = nil
        second.otherEnteredAt = try XCTUnwrap(fields["otherEnteredAt"]?.dateValue)
        var tablet = Book(rows: [second, first], cards: cards)
        try tablet.apply(.rebuild, now: now)
        XCTAssertEqual(tablet.wallet("cash")?.amount, 160_000)
        try tablet.apply(.notice(fromMoMo("third", 800)), now: now)
        XCTAssertEqual(tablet.rows["third"]?.item.isCounted, true)
        try tablet.apply(.notice(sent(to: "Techcombank")), now: now)
        XCTAssertEqual(tablet.suggestions(for: "second"), ["sent"])
        XCTAssertNil(tablet.rows["second"]?.joinID)
    }

    func testMarkFromAnotherWalletDoesNotConfirmMoMo() throws {
        var cards = wallets(cash: 200_000)
        cards.append(.init(id: "other", typed: 200_000, updatedAt: time(0)))
        var book = Book(cards: cards)
        try book.apply(.notice(fromMoMo("first", 10)), now: now)
        try book.apply(.mark("first", other: "other"), now: now)
        try book.apply(.notice(fromMoMo("next", 20)), now: now)
        XCTAssertEqual(book.rows["next"]?.item.isCounted, true)
        XCTAssertEqual(book.wallet("cash")?.amount, 200_000)
    }

    func testOnlyFullMatchingTopUpMemoCanMoveMoney() throws {
        for memo in ["NAP VI MOMO", "NAP VI MOMO 123 50000 VND", "NAP VI MOMO 123 50001 VND 26/12/26 10:52",
                     "NAP VI MOMO ABC 50000 VND 26/12/26 10:52", "NAP VI MOMO 123 50,000 VND 26/12/26 10:52",
                     "NAP VI MOMO 123 50000 VND quà tặng"] {
            let book = try posted([bank("b", 10, memo)])
            XCTAssertEqual(book.rows["b"]?.item.isCounted, true)
        }
        let book = try posted([bank("b", 10, "NAP  VI\tMOMO  123 50000 VND 2026-12-26 10:52")])
        XCTAssertEqual(book.rows["b"]?.otherCard, "cash")
    }

    func testLostBankNoticeRequiresExplicitCountAndJoiningIsManual() throws {
        var book = try posted([topUp()])
        XCTAssertEqual(book.rows["topUp"]?.possibleDuplicate, true)
        XCTAssertEqual(book.wallet("cash")?.amount, 200_000)
        XCTAssertFalse(totals(book).hasCountedItems)
        try book.apply(.count("topUp", true), now: now)
        try book.apply(.rebuild, now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 250_000)
        XCTAssertEqual(totals(book).incoming, 50_000)
        try book.apply(.count("topUp", false), now: now)
        try book.apply(.notice(bank("bank", 10)), now: now)
        XCTAssertEqual(book.suggestions(for: "bank"), ["topUp"])
        XCTAssertNil(book.rows["topUp"]?.joinID)
        try book.apply(.join("bank", "topUp"), now: now)
        XCTAssertEqual(book.rows["topUp"]?.possibleDuplicate, false)
        XCTAssertEqual(book.wallet("cash")?.amount, 250_000)
        try book.apply(.unmark("topUp"), now: now)
        XCTAssertEqual(book.rows["topUp"]?.possibleDuplicate, true)
        XCTAssertEqual(book.wallet("cash")?.amount, 200_000)
    }

    func testOwnPhoneTransferHoldsOnlyOneMatchingDebitInEveryOrder() throws {
        let a = try fromMoMo("bank", 10)
        let b = try sent(to: "Techcombank")
        let c = try parsed("second", 21, .momo, "Chuyển tiền thành công",
                           "Bạn đã chuyển thành công số tiền 50.000 đ đến Y (Techcombank), số tài khoản ***1111.")
        for order in [[a,b], [b,a], [a,b,c], [a,c,b], [b,a,c], [b,c,a], [c,a,b], [c,b,a]] {
            var book = Book(cards: cards, confirmedSenders: ["0900000001"])
            for row in order { try book.apply(.notice(row), now: now) }
            XCTAssertEqual(book.rows["sent"]?.possibleDuplicate, true)
            XCTAssertEqual(book.wallet("cash")?.amount, order.count == 2 ? 150_000 : 100_000)
            XCTAssertEqual(totals(book).outgoing, order.count == 2 ? 0 : 50_000)
            let merged = Array(book.rows.values)
            book = Book(rows: merged, cards: cards)
            try book.apply(.rebuild, now: now)
            XCTAssertEqual(book.rows["sent"]?.possibleDuplicate, true)
            try book.apply(.delete("bank"), now: now)
            XCTAssertEqual(book.rows["sent"]?.item.isCounted, true)
        }
        for other in [try sent(to: "Bank B"), try purchase()] {
            var book = Book(cards: cards, confirmedSenders: ["0900000001"])
            try book.apply(.notice(a), now: now)
            try book.apply(.notice(other), now: now)
            XCTAssertEqual(book.rows[other.id]?.item.isCounted, true)
        }
        var late = Book(cards: cards, confirmedSenders: ["0900000001"])
        try late.apply(.notice(b), now: now)
        try late.apply(.notice(fromMoMo("late", 621)), now: now)
        XCTAssertEqual(late.rows["sent"]?.item.isCounted, true)
    }

    func testLinkPreviewAsksWheneverHeldPaymentIsReleased() throws {
        let book = try posted([purchase(), bank("bank", 10, "Mua hàng")])
        let held = try XCTUnwrap(book.rows["shop"])
        XCTAssertTrue(held.possibleDuplicate)
        for spending in [false, true] {
            var preview = book
            try preview.apply(.link("shop", .init("loan", kind: .loan, spending: spending)), now: now)
            let linked = try XCTUnwrap(preview.rows["shop"])
            XCTAssertTrue(linked.releasesHold(from: held))
            XCTAssertFalse(linked.releasesHold(from: linked))
        }
        XCTAssertEqual(book.rows["shop"], held)
        XCTAssertNil(held.creditID)

        var matched = Book(rows: [entry("typed", 10), notice("payment", 12)])
        try matched.apply(.rebuild, now: now)
        let payment = try XCTUnwrap(matched.rows["payment"])
        XCTAssertTrue(payment.matchesEntry)
        try matched.apply(.link("payment", .init("loan", kind: .loan, spending: true)), now: now)
        let linked = try XCTUnwrap(matched.rows["payment"])
        XCTAssertTrue(linked.possibleDuplicate)
        XCTAssertFalse(linked.releasesHold(from: payment))
    }

    func testUndoCountPreviewExplainsEachProtectedChoice() throws {
        var book = try posted([purchase(), bank("bank", 10, "Mua hàng")])
        try book.apply(.count("shop", true), now: now)
        let counted = try XCTUnwrap(book.rows["shop"])
        XCTAssertTrue(counted.countedByUser)
        func blocker(_ row: Row) throws -> DuplicateBlocker? {
            var preview = Book(rows: [row, try XCTUnwrap(book.rows["bank"])], cards: cards)
            try preview.apply(.count("shop", false), now: now)
            return try XCTUnwrap(preview.rows["shop"]).duplicateBlocker
        }
        XCTAssertNil(try blocker(counted))
        var categorized = counted
        categorized.categoryID = "food"
        XCTAssertEqual(try blocker(categorized), .category)
        categorized.categoryFromRule = true
        XCTAssertNil(try blocker(categorized))
        var linked = book
        try linked.apply(.link("shop", .init("loan", kind: .loan, spending: true)), now: now)
        XCTAssertEqual(try blocker(XCTUnwrap(linked.rows["shop"])), .credit)
        var moved = book
        try moved.apply(.mark("shop", other: "bank"), now: now)
        XCTAssertEqual(try blocker(XCTUnwrap(moved.rows["shop"])), .move)
        XCTAssertEqual(book.rows["shop"], counted)
    }

    func testOnlyHandPickedCategoriesProtectPayments() throws {
        var shop = try purchase()
        shop.categoryID = "food"
        let debit = try bank("bank", 10, "Mua hàng")
        for learned in [false, true] {
            shop.categoryFromRule = learned
            for order in [[shop, debit], [debit, shop]] {
                let book = try posted(order)
                XCTAssertEqual(book.rows["shop"]?.possibleDuplicate, learned)
                XCTAssertEqual(try book.wouldCountAfterCategory("food", id: "shop", now: now), learned)
                XCTAssertFalse(try book.wouldCountAfterCategory(nil, id: "shop", now: now))
                XCTAssertFalse(try book.wouldCountAfterCategory("food", id: "bank", now: now))
                XCTAssertEqual(book.rows["shop"]?.possibleDuplicate, learned)
            }
        }
    }

    func testTwoTopUpsHoursApartHaveStableTotalsAcrossShuffles() throws {
        let rows = try [bank("a", 10), topUp("receipt", 12_000), topUp("other", 12_100),
                        bank("b", 4000, "NAP VI MOMO 987 50000 VND 26/12/2026 11:58:00"),
                        bank("purchase", 15, "Mua hàng"), received("Quà FT00000000000000")]
        for _ in 0..<32 {
            let order = rows.shuffled()
            let book = try posted(order)
            var batch = Book(cards: cards)
            try batch.apply(.notices(order), now: now)
            XCTAssertEqual(totals(batch), totals(book))
            XCTAssertEqual(batch.wallet("cash")?.amount, book.wallet("cash")?.amount)
            XCTAssertEqual(totals(book).incoming, 50_000)
            XCTAssertEqual(totals(book).outgoing, 50_000)
            XCTAssertEqual(book.wallet("cash")?.amount, 350_000)
            XCTAssertEqual(book.rows.values.filter(\.possibleDuplicate).count, 2)
        }
    }

    func testUndoBeatsSeparatelyMarkedCopyOnMergeUntilExplicitRemark() throws {
        var phone = try posted([bank("original", 20)])
        try phone.apply(.unmark("original"), now: now)
        let tablet = try posted([bank("early", 10)])
        var merged = Book(rows: Array(phone.rows.values) + Array(tablet.rows.values), cards: cards)
        try merged.apply(.rebuild, now: now)
        let once = merged.rows
        try merged.apply(.rebuild, now: now)
        XCTAssertTrue(merged.rows == once)
        XCTAssertEqual(merged.wallet("cash")?.amount, 200_000)
        XCTAssertEqual(totals(merged).outgoing, 50_000)
        try merged.apply(.mark("early", other: "cash"), now: now)
        try merged.apply(.rebuild, now: now)
        XCTAssertEqual(merged.wallet("cash")?.amount, 250_000)
    }

    func testExplicitJoinCanConfirmAndForgetSenderFromEitherSide() throws {
        for (id, peer) in [("bank", "sent"), ("sent", "bank")] {
            var book = try posted([fromFriend("bank", 10), sent(to: "Techcombank")])
            XCTAssertNil(book.momoSender(for: id))
            try book.apply(.join(id, peer), now: now)
            XCTAssertTrue(book.momoSender(for: id) == "0000000000")
            XCTAssertTrue(book.momoSender(for: peer) == "0000000000")
            try book.apply(.unmark(peer), now: now)
            XCTAssertNil(book.momoSender(for: id))
            XCTAssertNil(book.momoSender(for: peer))
        }
    }

    func testMissingWalletPaymentStillCountsWithoutPosting() throws {
        var book = Book(cards: [cards[0]])
        try book.apply(.notice(purchase()), now: now)
        XCTAssertEqual(totals(book).outgoing, 50_000)
        XCTAssertNil(book.rows["shop"]?.card)
        XCTAssertEqual(book.wallet("bank")?.amount, 500_000)
    }

    func testOnlyThisDevicesConfirmationCanMarkWithoutHistory() throws {
        let credit = try fromMoMo("credit", 10)
        var phone = Book(cards: cards, confirmedSenders: ["0900000001"])
        var tablet = Book(cards: cards)
        try phone.apply(.notice(credit), now: now)
        try tablet.apply(.notice(credit), now: now)
        XCTAssertEqual(phone.rows["credit"]?.otherCard, "cash")
        XCTAssertTrue(totals(tablet).hasCountedItems)
        try phone.apply(.delete("credit"), now: now)
        try phone.apply(.notice(fromMoMo("next", 900)), now: now)
        XCTAssertEqual(phone.rows["next"]?.otherCard, "cash")
    }

    func testOwnPhoneMatchRespectsExplicitChoicesOnTheMoMoDebit() throws {
        let bank = try fromMoMo("bank", 10)
        var categorized = try sent(to: "Techcombank")
        categorized.categoryName = "Đã chọn"
        var linked = try sent(to: "Techcombank")
        linked.creditID = "loan"
        linked.creditKind = .loan
        var counted = try sent(to: "Techcombank")
        counted.countedByUser = true
        for row in [categorized, linked, counted] {
            for order in [[bank, row], [row, bank]] {
                var book = Book(cards: cards, confirmedSenders: ["0900000001"])
                for part in order { try book.apply(.notice(part), now: now) }
                XCTAssertEqual(book.rows["sent"]?.possibleDuplicate, false)
            }
        }
    }

    func testSyntheticParsedWalletRowsPairOnceInEitherOrder() throws {
        let automatic = notice("a", 10, 100, balance: 900)
        let cash = notice("b", 610, 100, source: .momo)
        for order in [[automatic, cash], [cash, automatic]] {
            var book = Book(cards: wallets())
            for row in order { try book.apply(.notice(row), now: now) }
            XCTAssertEqual(book.rows["b"]?.possibleDuplicate, true)
            XCTAssertEqual(book.rows["b"]?.card, "cash")
            XCTAssertEqual(book.wallet("cash")?.amount, 500)
            XCTAssertEqual(book.wallet("bank")?.amount, 900)
            try book.apply(.notice(notice("c", 610, 100, source: .momo)), now: now)
            XCTAssertEqual(book.rows["c"]?.possibleDuplicate, false)
            XCTAssertEqual(book.wallet("cash")?.amount, 400)
            try book.apply(.delete("c"), now: now)
            try book.apply(.count("b", true), now: now)
            XCTAssertEqual(book.wallet("cash")?.amount, 400)
            try book.apply(.count("b", false), now: now)
            XCTAssertEqual(book.wallet("cash")?.amount, 500)
            try book.apply(.delete("a"), now: now)
            XCTAssertEqual(book.wallet("cash")?.amount, 400)
        }
        var book = Book(cards: wallets())
        try book.apply(.notice(automatic), now: now)
        try book.apply(.notice(notice("far", 611, 100, source: .momo)), now: now)
        try book.apply(.notice(notice("different", 10, 101, source: .momo)), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 299)
        XCTAssertTrue(book.suggestions(for: "a").isEmpty)
    }

    func testTypedMoveEditDeleteAndRejectInvalidEndpointsAtomically() throws {
        var book = Book(cards: wallets())
        var move = entry("move", 1, 100, card: "cash")
        move.otherCard = "saving"
        move.categoryID = "di-lai"
        try book.apply(.entry(move), now: time(1))
        let saved = try XCTUnwrap(book.rows["move"])
        XCTAssertEqual(book.rows.count, 1)
        XCTAssertEqual(saved.transfer, .betweenCards)
        XCTAssertFalse(saved.item.isCounted)
        XCTAssertNil(saved.categoryID)
        XCTAssertNil(saved.item.creditEntry(for: .loan, since: now))
        let figures = PeriodFigures([saved.item], period: .month, start: time(0), calendar: Calendar(identifier: .gregorian))
        XCTAssertFalse(figures.totals.hasCountedItems)
        XCTAssertTrue(figures.categories.isEmpty)
        XCTAssertEqual(figures.budget(limit: 100)?.spent, 0)
        XCTAssertEqual(figures.budget(limit: 100, categoryID: "di-lai")?.spent, 0)
        XCTAssertEqual(book.wallet("cash")?.amount, 400)
        XCTAssertEqual(book.wallet("saving")?.amount, 100)
        move.amount = 200
        move.otherCard = "bank"
        try book.apply(.entry(move), now: time(2))
        XCTAssertEqual(book.wallet("saving")?.amount, 0)
        XCTAssertEqual(book.wallet("cash")?.amount, 300)
        XCTAssertEqual(book.wallet("bank")?.amount, 1200)
        let valid = book.rows
        move.amount = 501
        XCTAssertThrowsError(try book.apply(.entry(move), now: now))
        move.amount = 100
        move.otherCard = "cash"
        XCTAssertThrowsError(try book.apply(.entry(move), now: now))
        move.otherCard = "credit"
        XCTAssertThrowsError(try book.apply(.entry(move), now: now))
        move.otherCard = "bank"
        move.creditID = "credit"
        move.creditKind = .card
        XCTAssertThrowsError(try book.apply(.entry(move), now: now))
        XCTAssertEqual(book.rows, valid)
        try book.apply(.delete("move"), now: now)
        XCTAssertEqual(book.wallet("cash")?.amount, 500)
        XCTAssertEqual(book.wallet("bank")?.amount, 1000)
    }

    func testAutomaticCoverageOfEitherLegAndFallbackAfterBankDeletion() throws {
        for incoming in [false, true] {
            var book = Book(cards: wallets())
            var move = entry("move", 20, 100, card: incoming ? "cash" : "bank")
            move.otherCard = incoming ? "bank" : "cash"
            let reading = notice("reading", 10, 100, incoming ? .incoming : .outgoing, balance: incoming ? 1100 : 900)
            try book.apply(.notice(reading), now: now)
            try book.apply(.entry(move), now: time(20))
            XCTAssertEqual(book.warnings, [.duplicate("reading")])
            XCTAssertEqual(book.rows["move"]?.coveredAt, time(10))
            XCTAssertEqual(book.wallet("cash")?.amount, incoming ? 400 : 600)
            XCTAssertEqual(book.wallet("bank")?.amount, incoming ? 1100 : 900)
            try book.apply(.delete("reading"), now: now)
            XCTAssertNil(book.rows["move"]?.coveredAt)
            XCTAssertEqual(book.wallet("bank")?.amount, incoming ? 1100 : 900)
            try book.apply(.notice(reading), now: now)
            XCTAssertEqual(book.rows["move"]?.coveredAt, time(10))
            XCTAssertEqual(book.wallet("bank")?.amount, incoming ? 1100 : 900)
        }
    }

    func testBankMoveMarkUnmarkAndConfirmJoinOnlyOnce() throws {
        for incoming in [false, true] {
            var book = Book(cards: wallets())
            let bank = notice("a", 10, 100, incoming ? .incoming : .outgoing, balance: incoming ? 1100 : 900)
            let cash = notice("b", 610, 100, incoming ? .outgoing : .incoming, source: .momo)
            try book.apply(.notice(bank), now: now)
            XCTAssertThrowsError(try book.apply(.mark("a", other: "bank"), now: now))
            try book.apply(.mark("a", other: "cash"), now: now)
            XCTAssertEqual(book.rows["a"]?.transfer, .betweenCards)
            XCTAssertEqual(book.wallet("cash")?.amount, incoming ? 400 : 600)
            XCTAssertEqual(book.wallet("bank")?.amount, incoming ? 1100 : 900)
            XCTAssertThrowsError(try book.apply(.link("a", .init("loan", kind: .loan)), now: now))
            try book.apply(.unmark("a"), now: now)
            XCTAssertEqual(book.wallet("cash")?.amount, 500)
            try book.apply(.notice(cash), now: now)
            XCTAssertTrue(book.rows.values.allSatisfy { $0.item.isCounted })
            XCTAssertEqual(book.suggestions(for: "a"), ["b"])
            XCTAssertEqual(book.suggestions(for: "b"), ["a"])
            try book.apply(.join("b", "a"), now: now)
            XCTAssertTrue(book.rows.values.allSatisfy { !$0.item.isCounted && $0.transfer == .betweenCards })
            XCTAssertEqual(book.wallet("cash")?.amount, incoming ? 400 : 600)
            XCTAssertEqual(book.wallet("bank")?.amount, incoming ? 1100 : 900)
            XCTAssertTrue(book.suggestions(for: "a").isEmpty)
            XCTAssertThrowsError(try book.apply(.join("a", "b"), now: now))
            try book.apply(.unmark("a"), now: now)
            XCTAssertTrue(book.rows.values.allSatisfy { $0.item.isCounted })
            try book.apply(.join("a", "b"), now: now)
            try book.apply(.delete("b"), now: now)
            XCTAssertNil(book.rows["a"]?.joinID)
            XCTAssertEqual(book.wallet("cash")?.amount, incoming ? 400 : 600)
        }
        var book = Book(cards: wallets())
        try book.apply(.notice(notice("a", 1, 100, balance: 900)), now: now)
        try book.apply(.notice(notice("b", 602, 100, .incoming, source: .momo)), now: now)
        XCTAssertTrue(book.suggestions(for: "a").isEmpty)
        XCTAssertThrowsError(try book.apply(.join("a", "b"), now: now))
    }
}

extension PostingTests {
    func testPromotingAJoinedReadingDoesNotDoublePostItsPartner() throws {
        var book = Book(cards: wallets())
        try book.apply(.notice(notice("bank", 10, 100, balance: 900)), now: now)
        try book.apply(.notice(notice("copy", 11, 100, balance: 900)), now: now)
        try book.apply(.notice(notice("cash", 12, 100, .incoming, source: .momo)), now: now)
        XCTAssertEqual(book.suggestions(for: "cash"), ["bank"])
        try book.apply(.join("bank", "cash"), now: now)
        try book.apply(.delete("bank"), now: now)
        XCTAssertNotNil(book.rows["copy"]?.joinID)
        XCTAssertEqual(book.rows["copy"]?.joinID, book.rows["cash"]?.joinID)
        XCTAssertEqual(book.wallet("bank")?.amount, 900)
        XCTAssertEqual(book.wallet("cash")?.amount, 600)
        try book.apply(.delete("copy"), now: now)
        XCTAssertNil(book.rows["cash"]?.joinID)
        XCTAssertEqual(book.wallet("bank")?.amount, 900)
        XCTAssertEqual(book.wallet("cash")?.amount, 600)
    }

    func testReassignCreditAndRemoveLinkReleasesOnlyIncompatiblePairs() throws {
        var book = Book(cards: wallets())
        let a = Book.Link("a", kind: .loan), b = Book.Link("b", kind: .loan)
        try book.apply(.notice(notice("bank", 10, 100, balance: 900)), now: now)
        try book.apply(.link("bank", a), now: now)
        try book.apply(.entry(entry("b", 11, 100, card: "bank"), payment: b), now: now)
        XCTAssertTrue(book.warnings.isEmpty)
        XCTAssertEqual(book.wallet("bank")?.amount, 800)
        try book.apply(.link("bank", b), now: now)
        XCTAssertEqual(book.rows["bank"]?.matchesEntry, true)
        XCTAssertEqual(book.wallet("bank")?.amount, 900)
        try book.apply(.link("bank", a), now: now)
        XCTAssertEqual(book.wallet("bank")?.amount, 800)
        try book.apply(.removeCredit("b"), now: now)
        XCTAssertEqual(book.rows["bank"]?.matchesEntry, true)
        XCTAssertEqual(book.rows["b"]?.transfer, .payDebt)
        XCTAssertEqual(book.wallet("bank")?.amount, 900)
    }

    func testMovingAnIncomeWarnsAboutTheWalletLosingItsFunds() throws {
        var book = Book(cards: wallets(cash: 0))
        var income = entry("in", 1, 100, .incoming, card: "cash")
        try book.apply(.entry(income), now: now)
        try book.apply(.entry(entry("out", 2, 80, card: "cash")), now: now)
        income.card = "saving"
        try book.apply(.entry(income), now: now)
        XCTAssertEqual(book.warnings, [.notEnough("cash", 20)])
        XCTAssertEqual(book.wallet("cash")?.amount, 0)
        XCTAssertEqual(book.wallet("saving")?.amount, 100)
    }
}
