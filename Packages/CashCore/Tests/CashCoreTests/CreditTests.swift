import CashCore
import Foundation
import XCTest

final class CreditTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, year: Int = 2024) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private let card = CreditTerms(kind: .card, schedule: .monthly(dueDay: 15, statementDay: 5))

    private func status(_ terms: CreditTerms, _ now: Date, typed: Int64 = 100, typedAt: Date? = nil,
                        created: Date? = nil, entries: [CreditEntry] = [], settled: Date? = nil) -> CreditStatus {
        Credit.status(typed: typed, typedAt: typedAt ?? date(1, 1, year: 2022),
                      createdAt: created ?? date(1, 1, year: 2022), terms: terms, entries: entries,
                      settledStatement: settled.map { Credit.dayKey($0, calendar: calendar) }, now: now, calendar: calendar)
    }

    private func entry(_ amount: Int64, _ date: Date, since: Date? = nil) -> CreditEntry {
        CreditEntry(amount: amount, date: date, since: since ?? date)
    }

    func testPrincipalCorrectionRejectsInterveningChargeWithoutBill() {
        let opened = status(card, date(1, 8))
        let fresh = status(card, date(1, 9), entries: [entry(25, date(1, 9))])
        XCTAssertEqual(fresh.owed, 125)
        XCTAssertTrue(fresh.conflictsWithCorrection(from: opened.owed, to: 110, billChanged: false))
        XCTAssertTrue(fresh.conflictsWithCorrection(from: opened.owed, to: 125, billChanged: false))
        XCTAssertTrue(fresh.conflictsWithCorrection(from: opened.owed, to: 100, billChanged: true))
        XCTAssertFalse(fresh.conflictsWithCorrection(from: opened.owed, to: 100, billChanged: false))
        XCTAssertFalse(opened.conflictsWithCorrection(from: opened.owed, to: 110, billChanged: false))
    }

    func testPictureBillMustReachCurrentWindowWithOrWithoutStatementDay() {
        let now = date(1, 10)
        for (schedule, start) in [(card.schedule, date(1, 6)),
                                  (CreditSchedule.monthly(dueDay: 25, statementDay: nil), date(1, 5))] {
            let older = start.addingTimeInterval(-1)
            XCTAssertTrue(Credit.isPreviousBill(0, capturedAt: older, schedule: schedule, now: now, calendar: calendar))
            XCTAssertFalse(Credit.isPreviousBill(40, capturedAt: start, schedule: schedule, now: now, calendar: calendar))
            XCTAssertFalse(Credit.isPreviousBill(nil, capturedAt: older, schedule: schedule, now: now, calendar: calendar))
        }
    }

    func testWholeDongRequiresConsistentThousands() {
        for value in ["1250000", "1.250.000", "1,250,000", " 1 250 000 ", "1\u{a0}250\u{a0}000"] {
            XCTAssertEqual(Credit.parseAmount(value), 1_250_000, value)
        }
        for value in ["", "1.250.000,00", "1.250,000", "1,5", "1.23", "1..000", "1  000",
                      ".000", "1000.", "1000.000", "-10", "10đ", "1 250\u{a0}000", "1000000000000"] {
            XCTAssertNil(Credit.parseAmount(value), value)
        }
        XCTAssertNil(Credit.parseAmount("0", allowZero: false))
        XCTAssertEqual(Credit.parseAmount("0"), 0)
        XCTAssertEqual(Credit.parseAmount(String(Portfolio.maximumAmount)), Portfolio.maximumAmount)
    }

    func testNewCardCanAlreadyHaveABillDueYesterday() {
        let now = date(12, 26, year: 2026)
        let terms = CreditTerms(kind: .card, schedule: .monthly(dueDay: 25, statementDay: nil))
        let status = Credit.status(typed: 894_000, typedAt: now, billed: 0, createdAt: now, terms: terms,
                                   entries: [], settledStatement: nil, now: now, calendar: calendar)
        XCTAssertEqual(status.state, .nothingDue(daysLeft: -1))
        XCTAssertEqual(status.owed, 894_000)
    }

    func testBilledPartExpiresAtNextCloseAndOnlyLaterPaymentsReduceIt() {
        let typedAt = date(1, 8)
        let paid = entry(-500_000, date(1, 10))
        func bill(_ now: Date, _ entries: [CreditEntry], billed: Int64? = 1_250_000) -> CreditStatus {
            Credit.status(typed: 7_500_000, typedAt: typedAt, billed: billed, createdAt: date(1, 1),
                          terms: card, entries: entries, settledStatement: nil, now: now, calendar: calendar)
        }
        let partial = bill(date(1, 12), [entry(-100, typedAt), paid, entry(50_000, date(1, 11))])
        XCTAssertEqual(partial.owed, 7_050_000)
        XCTAssertEqual(partial.state, .toPay(amount: 750_000, daysLeft: 3))
        XCTAssertEqual(bill(date(1, 12), [paid, entry(-750_000, date(1, 11))]).state, .settled)
        XCTAssertEqual(bill(date(1, 12), [], billed: 0).state, .nothingDue(daysLeft: 3))
        XCTAssertEqual(bill(date(1, 12), [], billed: nil).state, .toPay(amount: 7_500_000, daysLeft: 3))
        XCTAssertEqual(bill(date(2, 6), [paid]).state, .toPay(amount: 7_000_000, daysLeft: 9))
    }

    func testFirstDueSkipsEarlierCyclesAndClampsOnlyFebruary() {
        let terms = CreditTerms(kind: .loan, schedule: .monthly(dueDay: 31, statementDay: nil),
                                installment: 30, firstDue: date(1, 31))
        let now = date(9, 1, year: 2023)
        let early = status(terms, now)
        XCTAssertEqual(early.state, .notYet)
        XCTAssertNil(early.due)
        XCTAssertEqual(early.nextDue, date(1, 31))
        XCTAssertEqual(reminders(terms, early, now: now).first, date(1, 31, 9))
        let earlyAlerts = Credit.reminders(status: early, terms: terms, daysBefore: [7, 0], hour: 9, minute: 0,
                                         cycles: 2, now: now, calendar: calendar)
        XCTAssertEqual(earlyAlerts.map(\.fireDate), [date(1, 24, 9), date(1, 31, 9), date(2, 22, 9), date(2, 29, 9)])
        let advance = Credit.reminders(status: early, terms: terms, daysBefore: [7, 1], hour: 9, minute: 0,
                                       cycles: 1, now: now, calendar: calendar)
        XCTAssertEqual(advance.map(\.fireDate), [date(1, 24, 9), date(1, 30, 9)])
        XCTAssertEqual(status(terms, date(1, 20)).state, .notYet)
        XCTAssertEqual(status(terms, date(1, 31)).state, .toPay(amount: 30, daysLeft: 0))
        XCTAssertEqual(status(terms, date(2, 20)).due, date(2, 29))
        XCTAssertEqual(status(terms, date(3, 20)).due, date(3, 31))
    }

    func testWalletOpeningIsPrincipalEvenAfterCycleStarts() {
        let now = date(1, 12)
        for kind in [CreditKind.loan, .lent] {
            let terms = CreditTerms(kind: kind, schedule: .monthly(dueDay: 15, statementDay: nil), installment: 30)
            let opening = CreditEntry(amount: 100, date: now, since: now, isOpening: true)
            let wallet = status(terms, now, typed: 0, created: now, entries: [opening, entry(-10, now)])
            XCTAssertEqual(wallet, status(terms, now, created: now, entries: [entry(-10, now)]))
            XCTAssertEqual(wallet.state, .toPay(amount: 20, daysLeft: 3))
        }
    }

    func testSettlementIdentifiesStatementEvenWithSharedDueDay() {
        let terms = CreditTerms(kind: .card, schedule: .monthly(dueDay: 31, statementDay: 30))
        let first = status(terms, date(3, 5))
        let second = status(terms, date(3, 31), settled: date(3, 1))
        XCTAssertEqual(first.statementKey, 20240301)
        XCTAssertEqual(first.due, second.due)
        XCTAssertEqual(second.state, .toPay(amount: 100, daysLeft: 0))
    }

    func testCalendarKeysKeepDueAndSettlementAcrossZones() throws {
        var west = calendar
        west.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let key = Credit.dayKey(date(3, 31), calendar: calendar)
        let local = try XCTUnwrap(Credit.date(forDay: key, calendar: west))
        XCTAssertEqual(west.component(.day, from: local), 31)
        let value = Credit.status(typed: 100, typedAt: date(1, 1), createdAt: date(1, 1), terms: card,
                                  entries: [], settledStatement: Credit.dayKey(date(3, 6), calendar: calendar),
                                  now: local, calendar: west)
        XCTAssertEqual(value.state, .settled)
    }

    func testOverpaymentAddsToNetWithoutReducingOtherDebts() {
        let totals = CreditTotals(assets: 1_000_000, balances: [(.loan, 300_000), (.lent, 120_000), (.card, -50_000)])
        XCTAssertEqual(totals.debts, 300_000)
        XCTAssertEqual(totals.lent, 120_000)
        XCTAssertEqual(totals.net, 870_000)
        XCTAssertEqual(CreditTotals(assets: 0, balances: [(.card, .min)]).net, .max)
    }

    func testOnlyLoanRepaymentCanUseSpendingCategory() {
        XCTAssertTrue(Transfer.payDebt.isSpending(for: .loan, paymentsAreSpending: true))
        XCTAssertFalse(Transfer.payDebt.isSpending(for: .loan, paymentsAreSpending: false))
        XCTAssertFalse(Transfer.payDebt.isSpending(for: .card, paymentsAreSpending: true))
        XCTAssertFalse(Transfer.borrow.isSpending(for: .loan, paymentsAreSpending: true))
        XCTAssertFalse(Transfer.lend.isSpending(for: .lent, paymentsAreSpending: true))
    }

    func testSignedMovementsIgnoreReviewAndDuplicates() {
        let day = date(1, 6)
        func movement(_ kind: CreditKind, _ direction: Direction, _ transfer: Transfer? = nil,
                      review: Bool = false, duplicate: Bool = false) -> Int64? {
            LedgerItem(id: 1, date: day, direction: direction, amount: 42, needsReview: review,
                       possibleDuplicate: duplicate, transfer: transfer).creditEntry(for: kind, since: day)?.amount
        }
        XCTAssertEqual(movement(.card, .outgoing), 42)
        XCTAssertEqual(movement(.card, .incoming), -42)
        XCTAssertEqual(movement(.card, .outgoing, .payDebt), -42)
        XCTAssertEqual(movement(.loan, .outgoing), -42)
        XCTAssertEqual(movement(.loan, .incoming, .borrow), 42)
        XCTAssertEqual(movement(.lent, .outgoing, .lend), 42)
        XCTAssertEqual(movement(.lent, .incoming, .collect), -42)
        XCTAssertNil(movement(.loan, .outgoing, .payDebt, review: true))
        XCTAssertNil(movement(.lent, .incoming, .collect, duplicate: true))
    }

    func testStatementDayClosesAtLocalMidnightAndReplacesOverdueCycle() {
        let before = status(card, date(2, 5, 23, 59))
        XCTAssertEqual(before.due, date(1, 15))
        XCTAssertEqual(before.state, .toPay(amount: 100, daysLeft: -21))
        XCTAssertEqual(before.nextDue, date(2, 15))
        let after = status(card, date(2, 6))
        XCTAssertEqual(after.due, date(2, 15))
        XCTAssertEqual(after.state, .toPay(amount: 100, daysLeft: 9))
        XCTAssertEqual(after.nextDue, date(3, 15))
    }

    func testEarlierAndEqualDueDaysRollIntoNextMonth() {
        for day in [1, 5] {
            let terms = CreditTerms(kind: .card, schedule: .monthly(dueDay: day, statementDay: 5))
            let december = status(terms, date(12, 6, year: 2023))
            XCTAssertEqual(december.due, date(1, day))
            XCTAssertEqual(december.nextDue, date(2, day))
        }
    }

    func testMonthEndsClampWithoutDriftingInMarch() {
        let terms = CreditTerms(kind: .card, schedule: .monthly(dueDay: 31, statementDay: 31))
        for (year, last) in [(2023, 28), (2024, 29)] {
            let feb = status(terms, date(2, last, 23, year: year))
            XCTAssertEqual(feb.due, date(2, last, year: year))
            XCTAssertEqual(feb.nextDue, date(3, 31, year: year))
            XCTAssertEqual(status(terms, date(3, 1, year: year)).due, feb.nextDue)
        }
    }

    func testPurchasesUseTransactionDateAndPaymentsReduceOnlyThisStatement() {
        let now = date(1, 10)
        let purchases = [entry(20, date(1, 5, 23, 59), since: date(1, 8)), entry(80, date(1, 6))]
        let partial = status(card, now, entries: purchases + [entry(-30, now)])
        XCTAssertEqual(partial.owed, 170)
        XCTAssertEqual(partial.state, .toPay(amount: 90, daysLeft: 5))
        for payment in [Int64(-120), -150, -210] {
            let paid = status(card, now, entries: purchases + [entry(payment, now)])
            XCTAssertEqual(paid.owed, 200 + payment)
            XCTAssertEqual(paid.state, .settled)
        }
        XCTAssertEqual(status(card, now, typed: 0, entries: [entry(80, now)]).state, .nothingDue(daysLeft: 5))
    }

    func testRetypingAfterCloseReplacesStatementAndResetsPayments() {
        let typed = date(1, 8)
        let entries = [entry(-10, date(1, 7)), entry(100, typed), entry(40, date(1, 9)),
                       entry(-20, date(1, 3), since: date(1, 9))]
        let result = status(card, date(1, 10), typedAt: typed, entries: entries)
        XCTAssertEqual(result.owed, 120)
        XCTAssertEqual(result.state, .toPay(amount: 80, daysLeft: 5))
    }

    func testCreationAndPaidMarkerUseLocalDays() {
        let late = status(card, date(1, 20), created: date(1, 16))
        XCTAssertEqual(late.state, .notYet)
        XCTAssertEqual(late.nextDue, date(2, 15))
        XCTAssertEqual(status(card, date(1, 20), created: date(1, 15, 22)).state,
                       .toPay(amount: 100, daysLeft: -5))
        XCTAssertEqual(status(card, date(1, 10), settled: date(1, 6, 21)).state, .settled)
        XCTAssertEqual(status(card, date(2, 10), settled: date(1, 6, 21)).state,
                       .toPay(amount: 100, daysLeft: 5))
    }

    func testNoStatementStartsTwentyDaysBeforeDueAndCapsInstallments() {
        let schedule = CreditSchedule.monthly(dueDay: 10, statementDay: nil)
        let start = date(1, 21)
        for kind in [CreditKind.loan, .lent] {
            let terms = CreditTerms(kind: kind, schedule: schedule, installment: 30)
            XCTAssertEqual(status(terms, date(1, 20, 23)).due, date(1, 10))
            let partial = status(terms, start, entries: [entry(-10, start)])
            XCTAssertEqual(partial.due, date(2, 10))
            XCTAssertEqual(partial.state, .toPay(amount: 20, daysLeft: 20))
            XCTAssertEqual(status(terms, start, typed: 12).state, .toPay(amount: 12, daysLeft: 20))
            XCTAssertEqual(status(terms, start, entries: [entry(-30, start)]).state, .settled)
            let whole = CreditTerms(kind: kind, schedule: schedule)
            XCTAssertEqual(status(whole, start).state, .toPay(amount: 100, daysLeft: 20))
        }
    }

    func testSingleDateUsesWholeBalanceAndIgnoresPaidMarker() {
        for kind in [CreditKind.loan, .lent] {
            let terms = CreditTerms(kind: kind, schedule: .once(date(1, 15, 18)), installment: 10)
            let before = status(terms, date(1, 14, 23), settled: date(1, 15))
            XCTAssertEqual(before.due, date(1, 15))
            XCTAssertNil(before.nextDue)
            XCTAssertNil(before.statementKey)
            XCTAssertEqual(before.state, .toPay(amount: 100, daysLeft: 1))
            XCTAssertEqual(status(terms, date(1, 15, 22)).state, .toPay(amount: 100, daysLeft: 0))
            let partial = status(terms, date(2, 15), created: date(1, 16), entries: [entry(-30, date(1, 20))])
            XCTAssertEqual(partial.owed, 70)
            XCTAssertEqual(partial.state, .toPay(amount: 70, daysLeft: -31))
            XCTAssertEqual(status(terms, date(2, 15), entries: [entry(-100, date(1, 20))]).state, .settled)
        }
    }

    func testNothingDueKeepsAdvanceAndSameDayRemindersOnly() {
        let now = date(1, 12, 9, 30)
        let empty = status(card, now, typed: 0)
        let reminders = Credit.reminders(status: empty, terms: card, daysBefore: Set([3, 1, 1, 0]),
                                         hour: 9, minute: 30, cycles: 2, now: now, calendar: calendar)
        XCTAssertEqual(reminders.map(\.daysLeft), [1, 0, 3, 1, 0])
        XCTAssertEqual(reminders.map(\.fireDate), [
            date(1, 14, 9, 30), date(1, 15, 9, 30),
            date(2, 12, 9, 30), date(2, 14, 9, 30), date(2, 15, 9, 30)
        ])
        XCTAssertFalse(reminders.contains { $0.daysLeft < 0 })
        XCTAssertEqual(reminders.last?.due, date(2, 15))
    }

    private func reminders(_ terms: CreditTerms, _ value: CreditStatus, now: Date, cycles: Int = 3) -> [Date] {
        Credit.reminders(status: value, terms: terms, daysBefore: [0], hour: 9, minute: 0,
                         cycles: cycles, now: now, calendar: calendar).map(\.fireDate)
    }

    func testSettlingOnlyOneCyclePreservesLaterReminders() {
        let now = date(1, 12)
        for kind in CreditKind.allCases {
            let terms = CreditTerms(kind: kind, schedule: .monthly(dueDay: 31, statementDay: 5))
            let paid = status(terms, now, settled: date(1, 6))
            XCTAssertEqual(reminders(terms, paid, now: now), [date(2, 29, 9), date(3, 31, 9)])
            let zero = status(terms, now, entries: [entry(-100, now)])
            XCTAssertEqual(reminders(terms, zero, now: now), kind == .card ? [date(2, 29, 9), date(3, 31, 9)] : [])
        }
        let late = date(1, 16)
        XCTAssertEqual(reminders(card, status(card, late, created: late), now: late, cycles: 2), [date(2, 15, 9)])
    }

    func testOnceAndUndatedReminders() {
        let now = date(1, 12)
        for kind in [CreditKind.loan, .lent] {
            let terms = CreditTerms(kind: kind, schedule: .once(date(1, 15)))
            let open = status(terms, now)
            XCTAssertEqual(reminders(terms, open, now: now), [date(1, 15, 9), date(1, 16, 9)])
            XCTAssertTrue(reminders(terms, open, now: now, cycles: 0).isEmpty)
            XCTAssertTrue(reminders(terms, open, now: date(1, 16, 9)).isEmpty)
            XCTAssertTrue(reminders(terms, status(terms, now, typed: 0), now: now).isEmpty)
            let undated = CreditTerms(kind: kind, schedule: .none)
            XCTAssertTrue(reminders(undated, status(undated, now), now: now).isEmpty)
        }
    }

    func testClampedStatementAndDueOnSameDayUseFirstLaterDueDate() {
        let terms = CreditTerms(kind: .card, schedule: .monthly(dueDay: 31, statementDay: 30))
        let jan = status(terms, date(1, 31))
        XCTAssertEqual(jan.nextDue, date(3, 31))
        let now = date(3, 1)
        let feb = status(terms, now)
        XCTAssertEqual(feb.due, date(3, 31))
        XCTAssertEqual(reminders(terms, feb, now: now, cycles: 2), [date(3, 31, 9), date(4, 1, 9)])
    }

    func testLocalReminderTimeAcrossDaylightSavingChange() {
        var eastern = Calendar(identifier: .gregorian)
        eastern.timeZone = TimeZone(identifier: "America/New_York")!
        func local(_ day: Int, _ hour: Int) -> Date {
            eastern.date(from: DateComponents(year: 2024, month: 3, day: day, hour: hour))!
        }
        let now = local(9, 23)
        let terms = CreditTerms(kind: .lent, schedule: .once(local(11, 12)))
        let value = Credit.status(typed: 50, typedAt: now, createdAt: now, terms: terms,
                                  entries: [], settledStatement: nil, now: now, calendar: eastern)
        XCTAssertEqual(value.state, .toPay(amount: 50, daysLeft: 2))
        let alerts = Credit.reminders(status: value, terms: terms, daysBefore: [1, 0], hour: 9, minute: 0,
                                      cycles: 1, now: now, calendar: eastern)
        XCTAssertEqual(alerts.map(\.fireDate), [local(10, 9), local(11, 9), local(12, 9)])
    }

    func testOpenBalancesAndSaturation() {
        let terms = CreditTerms(kind: .lent, schedule: .none)
        let now = date(3, 1)
        let open = status(terms, now, typed: .max, entries: [entry(50, now)])
        XCTAssertEqual(open.owed, .max)
        XCTAssertEqual(open.state, .open)
        XCTAssertNil(open.due)
        XCTAssertNil(open.nextDue)
        let overpaid = status(terms, now, typed: -1, entries: [entry(.min, now)])
        XCTAssertEqual(overpaid.owed, .min)
        XCTAssertEqual(overpaid.state, .settled)

        let paid = status(card, date(1, 10), typed: .max, entries: [entry(.min, date(1, 9))])
        XCTAssertEqual(paid.owed, -1)
        XCTAssertEqual(paid.state, .settled)
    }
}
