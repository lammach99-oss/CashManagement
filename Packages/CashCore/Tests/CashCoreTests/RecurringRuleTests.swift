import CashCore
import Foundation
import XCTest

final class RecurringRuleTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, year: Int = 2024) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testDay31ClampsWithoutDriftingAndTodayIsAlreadyOpenAtLocalMidnight() {
        let rule = RecurringRule(day: 31, everyMonths: 1, start: date(1, 31, 18))
        let result = rule.schedule(now: date(4, 30), hour: 8, cycles: 0, calendar: calendar)
        XCTAssertEqual(result.open, [date(1, 31), date(2, 29), date(3, 31), date(4, 30)])
        XCTAssertEqual(result.nextDue, date(5, 31))
        XCTAssertTrue(result.reminders.isEmpty)
    }

    func testIntervalFromStartMonthInclusiveEndAndNoDatesBeforeStart() {
        let rule = RecurringRule(day: 1, everyMonths: 2, start: date(1, 2), end: date(7, 1))
        let early = rule.schedule(now: date(1, 1), hour: 7, cycles: 0, calendar: calendar)
        XCTAssertTrue(early.open.isEmpty)
        XCTAssertEqual(early.nextDue, date(3, 1))
        let late = rule.schedule(now: date(8, 1), hour: 7, cycles: 2, calendar: calendar)
        XCTAssertEqual(late.open, [date(3, 1), date(5, 1), date(7, 1)])
        XCTAssertNil(late.nextDue)
        XCTAssertTrue(late.reminders.isEmpty)
    }

    func testSavedAndSkippedDatesAreHandledByLocalDayIncludingFutureDates() {
        let rule = RecurringRule(day: 31, everyMonths: 1, start: date(12, 1),
                                 handled: [date(12, 31, 21), date(2, 28, year: 2025), date(3, 31, year: 2025)])
        let result = rule.schedule(now: date(2, 28, 1, year: 2025), hour: 6, cycles: 1, calendar: calendar)
        XCTAssertEqual(result.open, [date(1, 31, year: 2025)])
        XCTAssertEqual(result.nextDue, date(4, 30, year: 2025))
        XCTAssertEqual(result.reminders.map(\.fireDate), [date(4, 30, 6, year: 2025), date(5, 1, 6, year: 2025)])
    }

    func testRemindAtGivenHourTwiceAcrossMonthEndAndKeepOnlyFutureAlerts() {
        let rule = RecurringRule(day: 31, everyMonths: 1, start: date(1, 1), end: date(2, 29))
        let early = rule.schedule(now: date(1, 31, 1), hour: 8, cycles: 2, calendar: calendar)
        XCTAssertEqual(early.reminders.map(\.fireDate), [date(1, 31, 8), date(2, 1, 8), date(2, 29, 8), date(3, 1, 8)])
        XCTAssertEqual(early.reminders.map(\.due), [date(1, 31), date(1, 31), date(2, 29), date(2, 29)])
        let due = rule.schedule(now: date(1, 31, 8), hour: 8, cycles: 1, calendar: calendar)
        XCTAssertEqual(due.reminders.map(\.fireDate), [date(2, 1, 8)])
        let after = rule.schedule(now: date(3, 1, 7), hour: 8, cycles: 3, calendar: calendar)
        XCTAssertEqual(after.reminders.map(\.fireDate), [date(3, 1, 8)])
        XCTAssertNil(after.nextDue)
    }

    func testHandlingYesterdayCancelsSecondReminder() {
        let rule = RecurringRule(day: 15, everyMonths: 1, start: date(1, 15), handled: [date(1, 15)])
        let result = rule.schedule(now: date(1, 16), hour: 9, cycles: 1, calendar: calendar)
        XCTAssertTrue(result.open.isEmpty)
        XCTAssertEqual(result.reminders.map(\.fireDate), [date(2, 15, 9), date(2, 16, 9)])
    }
}
