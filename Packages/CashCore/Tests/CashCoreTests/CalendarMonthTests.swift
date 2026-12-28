import CashCore
import Foundation
import XCTest

final class CalendarMonthTests: XCTestCase {
    private func makeCalendar(identifier: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: identifier)!
        return calendar
    }

    private func date(
        _ year: Int,
        _ month: Int,
        _ day: Int,
        hour: Int = 12,
        minute: Int = 0,
        calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func item(
        _ id: Int,
        _ date: Date,
        _ amount: Int64?,
        _ direction: Direction? = .outgoing,
        review: Bool = false,
        duplicate: Bool = false,
        transfer: Transfer? = nil
    ) -> LedgerItem<Int> {
        LedgerItem(
            id: id,
            date: date,
            direction: direction,
            amount: amount,
            needsReview: review,
            possibleDuplicate: duplicate,
            transfer: transfer
        )
    }

    private func dailyBuckets(_ items: [LedgerItem<Int>], month: Date, calendar: Calendar) -> [ReportBucket] {
        let start = Ledger.month(of: month, calendar: calendar)
        return PeriodFigures(items, period: .month, start: start, calendar: calendar).chartBuckets
    }

    func testShortAmountFormattingAndBoundaries() {
        XCTAssertEqual(ShortAmount.format(0), "0")
        XCTAssertEqual(ShortAmount.format(5), "5")
        XCTAssertEqual(ShortAmount.format(999), "999")
        XCTAssertEqual(ShortAmount.format(1_000), "1k")
        XCTAssertEqual(ShortAmount.format(1_099), "1k")
        XCTAssertEqual(ShortAmount.format(1_100), "1,1k")
        XCTAssertEqual(ShortAmount.format(85_000), "85k")
        XCTAssertEqual(ShortAmount.format(999_999), "999,9k")
        XCTAssertEqual(ShortAmount.format(1_000_000), "1tr")
        XCTAssertEqual(ShortAmount.format(1_200_000), "1,2tr")
        XCTAssertEqual(ShortAmount.format(1_299_999), "1,2tr")
        XCTAssertEqual(ShortAmount.format(20_000_000), "20tr")
        XCTAssertEqual(ShortAmount.format(999_999_999), "999,9tr")
        XCTAssertEqual(ShortAmount.format(1_000_000_000), "1tỷ")
        XCTAssertEqual(ShortAmount.format(1_500_000_000), "1,5tỷ")
        XCTAssertEqual(ShortAmount.format(Int64.max), "9223372036,8tỷ")
        XCTAssertEqual(ShortAmount.format(Int64.min), "9223372036,8tỷ")
        XCTAssertEqual(ShortAmount.format(85_000, hidden: true), ShortAmount.masked)
        XCTAssertEqual(ShortAmount.format(0, hidden: true), "\u{2022}\u{2022}\u{2022}")
    }

    func testMonthStartingSunday() {
        let calendar = makeCalendar(identifier: "Asia/Ho_Chi_Minh")
        // March 2026 starts on Sunday (March 1, 2026).
        let march = date(2026, 3, 1, calendar: calendar)
        let now = date(2026, 3, 15, calendar: calendar)
        let grid = MonthGrid.make([LedgerItem<Int>](), month: march, now: now, calendar: calendar)

        XCTAssertEqual(grid.weeks.count, 6)
        XCTAssertTrue(grid.weeks.allSatisfy { $0.count == 7 })
        XCTAssertEqual(grid.weeks[0].map(\.day), [23, 24, 25, 26, 27, 28, 1])
        XCTAssertEqual(grid.weeks[0].map(\.isInMonth), [false, false, false, false, false, false, true])
        XCTAssertTrue(grid.weeks[0][6].isSunday)
        XCTAssertTrue(grid.weeks[0][6].isSelectable)
        XCTAssertFalse(grid.weeks[0][0].isSelectable)
        XCTAssertEqual(grid.monthDays.count, 31)
        XCTAssertEqual(grid.defaultSelectedDay, calendar.startOfDay(for: now))
    }

    func testFebruary2027FourExactWeeks() {
        let calendar = makeCalendar(identifier: "Asia/Ho_Chi_Minh")
        // February 2027 starts on Monday and has 28 days (4 exact weeks, no padding).
        let feb = date(2027, 2, 1, calendar: calendar)
        let now = date(2027, 2, 20, calendar: calendar)
        let grid = MonthGrid.make([LedgerItem<Int>](), month: feb, now: now, calendar: calendar)

        XCTAssertEqual(grid.weeks.count, 4)
        XCTAssertTrue(grid.weeks.allSatisfy { $0.count == 7 })
        XCTAssertTrue(grid.weeks.flatMap { $0 }.allSatisfy(\.isInMonth))
        XCTAssertEqual(grid.weeks[0][0].day, 1)
        XCTAssertEqual(grid.weeks[3][6].day, 28)
        XCTAssertTrue(grid.weeks[3][6].isSunday)
        XCTAssertTrue(grid.weeks[3][6].isFuture)
        XCTAssertFalse(grid.weeks[3][6].isSelectable)
        XCTAssertTrue(grid.cell(for: calendar.startOfDay(for: now))?.isToday == true)
        XCTAssertEqual(dailyBuckets([LedgerItem<Int>](), month: feb, calendar: calendar).count, 28)
    }

    func testGapDaysAreReachableWithoutAddingTransactions() throws {
        let calendar = makeCalendar(identifier: "Asia/Ho_Chi_Minh")
        let payment = date(2026, 3, 3, calendar: calendar)
        let gap = date(2026, 3, 8, hour: 23, calendar: calendar)
        let now = date(2026, 4, 1, calendar: calendar)
        let items = [item(1, payment, 85_000)]
        let grid = MonthGrid.make(items, month: payment, now: now, calendar: calendar,
                                  gapDates: [payment, gap, gap, now])
        let day = try XCTUnwrap(grid.cell(for: calendar.startOfDay(for: gap)))
        XCTAssertTrue(day.isSelectable && day.hasActivity && day.hasGap)
        XCTAssertEqual(day.itemCount, 0)
        XCTAssertEqual(day.outgoing, 0)
        XCTAssertEqual(day.incoming, 0)
        XCTAssertEqual(grid.defaultSelectedDay, day.date)
        XCTAssertEqual(grid.weeks.flatMap { $0 }.filter(\.hasGap).map(\.day), [3, 8])
        XCTAssertEqual(grid.summary, MonthGrid.make(items, month: payment, now: now, calendar: calendar).summary)
    }

    func testLeapYearFebruary2024() {
        let calendar = makeCalendar(identifier: "Asia/Ho_Chi_Minh")
        let feb = date(2024, 2, 1, calendar: calendar)
        let leapDay = date(2024, 2, 29, hour: 9, calendar: calendar)
        let now = date(2024, 3, 5, calendar: calendar)
        let items = [
            item(1, date(2024, 2, 10, calendar: calendar), 85_000),
            item(2, leapDay, 1_200_000)
        ]

        let grid = MonthGrid.make(items, month: feb, now: now, calendar: calendar)
        XCTAssertEqual(grid.weeks.count, 5)
        XCTAssertEqual(grid.monthDays.count, 29)
        let leapCell = grid.cell(for: calendar.startOfDay(for: leapDay))
        XCTAssertEqual(leapCell?.day, 29)
        XCTAssertEqual(leapCell?.outgoing, 1_200_000)
        XCTAssertEqual(grid.defaultSelectedDay, calendar.startOfDay(for: leapDay))

        let daily = dailyBuckets(items, month: feb, calendar: calendar)
        XCTAssertEqual(daily.count, 29)
        XCTAssertEqual(daily[9].outgoing, 85_000)
        XCTAssertEqual(daily[28].outgoing, 1_200_000)
    }

    func testTimeZonesAndDSTTransitions() {
        let vn = makeCalendar(identifier: "Asia/Ho_Chi_Minh")
        let ny = makeCalendar(identifier: "America/New_York")

        // 2026-12-01 00:30 in Vietnam is 2026-11-30 12:30 in New York.
        let instant = date(2026, 12, 1, hour: 0, minute: 30, calendar: vn)
        let items = [item(1, instant, 50_000)]

        let vnDec = MonthGrid.make(items, month: date(2026, 12, 1, calendar: vn), now: date(2026, 12, 24, calendar: vn), calendar: vn)
        let nyDec = MonthGrid.make(items, month: date(2026, 12, 1, calendar: ny), now: date(2026, 12, 24, calendar: ny), calendar: ny)
        let nyNov = MonthGrid.make(items, month: date(2026, 11, 1, calendar: ny), now: date(2026, 12, 24, calendar: ny), calendar: ny)

        XCTAssertEqual(vnDec.monthDays[0].outgoing, 50_000)
        XCTAssertEqual(nyDec.monthDays[0].outgoing, 0)
        XCTAssertEqual(nyNov.monthDays[29].outgoing, 50_000)

        // March 2026 (spring forward) and November 2026 (fall back) in America/New_York.
        let nyMarch = MonthGrid.make([LedgerItem<Int>](), month: date(2026, 3, 1, calendar: ny), now: date(2026, 4, 1, calendar: ny), calendar: ny)
        XCTAssertEqual(nyMarch.monthDays.map(\.day), Array(1...31))
        let nyMarchDaily = dailyBuckets([LedgerItem<Int>](), month: date(2026, 3, 1, calendar: ny), calendar: ny)
        XCTAssertEqual(nyMarchDaily.count, 31)

        let nyNovDays = MonthGrid.make([LedgerItem<Int>](), month: date(2026, 11, 1, calendar: ny), now: date(2026, 12, 1, calendar: ny), calendar: ny)
        XCTAssertEqual(nyNovDays.monthDays.map(\.day), Array(1...30))
        let nyNovDaily = dailyBuckets([LedgerItem<Int>](), month: date(2026, 11, 1, calendar: ny), calendar: ny)
        XCTAssertEqual(nyNovDaily.count, 30)
    }

    func testExclusionsAndSaturation() {
        let calendar = makeCalendar(identifier: "Asia/Ho_Chi_Minh")
        let dec = date(2026, 12, 1, calendar: calendar)
        let day5 = date(2026, 12, 5, calendar: calendar)
        let day10 = date(2026, 12, 10, calendar: calendar)
        let now = date(2026, 12, 24, calendar: calendar)

        let items = [
            item(1, day5, Int64.max, .outgoing),
            item(2, day5, 500, .outgoing),
            item(3, day5, Int64.max, .incoming),
            item(4, day5, 250, .incoming),
            item(5, day10, 100_000, .outgoing, review: true),
            item(6, day10, 200_000, .outgoing, duplicate: true),
            item(7, day10, 300_000, .outgoing, transfer: .payDebt),
            item(8, day10, 50_000, .incoming)
        ]

        let grid = MonthGrid.make(items, month: dec, now: now, calendar: calendar)
        let cell5 = grid.cell(for: calendar.startOfDay(for: day5))
        let cell10 = grid.cell(for: calendar.startOfDay(for: day10))

        XCTAssertEqual(cell5?.outgoing, Int64.max)
        XCTAssertEqual(cell5?.incoming, Int64.max)
        XCTAssertEqual(cell10?.outgoing, 0)
        XCTAssertEqual(cell10?.incoming, 50_000)
        XCTAssertEqual(cell10?.itemCount, 4)

        let daily = dailyBuckets(items, month: dec, calendar: calendar)
        XCTAssertEqual(daily[4].outgoing, Int64.max)
        XCTAssertEqual(daily[4].incoming, Int64.max)
        XCTAssertEqual(daily[9].outgoing, 0)
        XCTAssertEqual(daily[9].incoming, 50_000)
    }
}
