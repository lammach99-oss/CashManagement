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
                      settledDue: settled, now: now, calendar: calendar)
    }

    private func entry(_ amount: Int64, _ date: Date, since: Date? = nil) -> CreditEntry {
        CreditEntry(amount: amount, date: date, since: since ?? date)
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
        XCTAssertEqual(status(card, date(1, 10), settled: date(1, 15, 21)).state, .settled)
        XCTAssertEqual(status(card, date(2, 10), settled: date(1, 15, 21)).state,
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
            XCTAssertEqual(before.state, .toPay(amount: 100, daysLeft: 1))
            XCTAssertEqual(status(terms, date(1, 15, 22)).state, .toPay(amount: 100, daysLeft: 0))
            let partial = status(terms, date(2, 15), created: date(1, 16), entries: [entry(-30, date(1, 20))])
            XCTAssertEqual(partial.owed, 70)
            XCTAssertEqual(partial.state, .toPay(amount: 70, daysLeft: -31))
            XCTAssertEqual(status(terms, date(2, 15), entries: [entry(-100, date(1, 20))]).state, .settled)
        }
    }

    func testRemindersSkipExactFireTimeAndOnlyCurrentCycleHasOverdueAlert() {
        let now = date(1, 12, 9, 30)
        let empty = status(card, now, typed: 0)
        let reminders = Credit.reminders(status: empty, terms: card, daysBefore: Set([3, 1, 1, 0]),
                                         hour: 9, minute: 30, cycles: 2, now: now, calendar: calendar)
        XCTAssertEqual(reminders.map(\.daysLeft), [1, 0, -1, 3, 1, 0])
        XCTAssertEqual(reminders.map(\.fireDate), [
            date(1, 14, 9, 30), date(1, 15, 9, 30), date(1, 16, 9, 30),
            date(2, 12, 9, 30), date(2, 14, 9, 30), date(2, 15, 9, 30)
        ])
        XCTAssertEqual(reminders.first { $0.daysLeft == -1 }?.due, date(1, 15))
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
            let paid = status(terms, now, settled: date(1, 31))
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
                                  entries: [], settledDue: nil, now: now, calendar: eastern)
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
