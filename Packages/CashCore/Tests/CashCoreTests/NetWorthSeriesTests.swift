import CashCore
import Foundation
import XCTest

final class NetWorthSeriesTests: XCTestCase {
    private let calendar = Prices.calendar

    private func date(_ month: Int, _ day: Int, year: Int = 2024) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func row(_ day: Date, _ assets: Int64) -> NetWorthSeries.Day {
        (day, CreditTotals(debts: 0, lent: 0, assets: assets))
    }

    func testCreditNetAndCarryOnlyBetweenKnownDays() {
        let totals = CreditTotals(debts: 50, lent: 20, assets: 100, overpaid: 10)
        let rows: [NetWorthSeries.Day] = [row(date(2, 5), 90), (date(2, 3), totals), row(date(2, 8), 110)]
        let chart = NetWorthSeries(rows, range: .month, today: date(2, 7), calendar: calendar)
        XCTAssertEqual(chart.points.map(\.day), [date(2, 3), date(2, 4), date(2, 5)])
        XCTAssertEqual(chart.points.map(\.net), [80, 80, 90])
        XCTAssertEqual(chart.change?.amount, 10)
        XCTAssertEqual(chart.change?.percent, 12.5)
    }

    func testCalendarRangesCarryAnEarlierReadingToStartAndCompareAgainstIt() {
        let rows = [row(date(1, 1, year: 2023), 400), row(date(12, 30, year: 2023), 200),
                    row(date(2, 28), 100), row(date(3, 2), 90), row(date(3, 31), 75)]
        func series(_ range: NetWorthSeries.Range) -> NetWorthSeries {
            NetWorthSeries(rows, range: range, today: date(3, 31), calendar: calendar)
        }
        XCTAssertEqual(series(.month).points.first?.day, date(2, 29))
        XCTAssertEqual(series(.month).change?.amount, -25)
        XCTAssertEqual(series(.month).change?.percent, -25)
        XCTAssertEqual(series(.threeMonths).points.first?.day, date(12, 31, year: 2023))
        XCTAssertEqual(series(.threeMonths).change?.amount, -125)
        XCTAssertEqual(series(.year).points.first?.day, date(3, 31, year: 2023))
        XCTAssertEqual(series(.year).change?.amount, -325)
        XCTAssertEqual(series(.all).points.first?.day, date(1, 1, year: 2023))
    }

    func testOnlyShowPercentForPositiveStartingValue() {
        for start in [Int64(0), -100] {
            let rows = [row(date(1, 1), start), row(date(1, 2), 20)]
            let chart = NetWorthSeries(rows, range: .all, today: date(1, 2), calendar: calendar)
            XCTAssertEqual(chart.change?.amount, 20 - start)
            XCTAssertNil(chart.change?.percent)
        }
    }

    func testNoDataInRangeHasNoChangeAndNoInventedDays() {
        let rows = [row(date(1, 1), 5)]
        let chart = NetWorthSeries(rows, range: .month, today: date(3, 1), calendar: calendar)
        XCTAssertTrue(chart.points.isEmpty)
        XCTAssertNil(chart.change)
    }

    func testLongSeriesKeepsBothEndpointsAndIsolatedExtremesInDateOrder() {
        let start = date(1, 1)
        let values = (0...365).map { index -> NetWorthSeries.Day in
            let day = calendar.date(byAdding: .day, value: index, to: start)!
            if index == 41 { return row(day, -900) }
            if index == 42 { return row(day, 900) }
            return row(day, Int64(index + 1))
        }
        let chart = NetWorthSeries(values, range: .all, today: date(12, 31), calendar: calendar)
        let days = chart.points.map(\.day)
        XCTAssertLessThanOrEqual(days.count, 120)
        XCTAssertEqual(days, Set(days).sorted())
        XCTAssertEqual(days.first, start)
        XCTAssertEqual(days.last, date(12, 31))
        XCTAssertEqual(chart.points.map(\.net).min(), -900)
        XCTAssertEqual(chart.points.map(\.net).max(), 900)
        XCTAssertEqual(chart.change?.amount, 365)
    }

    func testKnownStartBeatsEarlierReadingAndSinglePointHasZeroChange() {
        let rows = [row(date(1, 5), 10), row(date(2, 5), 50)]
        let chart = NetWorthSeries(rows, range: .month, today: date(3, 5), calendar: calendar)
        XCTAssertEqual(chart.points.map(\.net), [50])
        XCTAssertEqual(chart.change?.amount, 0)
        XCTAssertEqual(chart.change?.percent, 0)
    }
}
