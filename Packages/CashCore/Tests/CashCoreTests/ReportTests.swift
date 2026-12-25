import CashCore
import Foundation
import XCTest

final class ReportTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return c
    }

    private func date(_ year: Int, _ month: Int, _ day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func item(_ id: Int, _ date: Date, _ amount: Int64? = 5, _ direction: Direction? = .outgoing,
                      review: Bool = false, duplicate: Bool = false) -> LedgerItem<Int> {
        LedgerItem(id: id, date: date, direction: direction, amount: amount,
                   needsReview: review, possibleDuplicate: duplicate)
    }

    func testQuarterAndYearEdgesAtLocalMidnight() {
        let april = date(2024, 4)
        let january = date(2024, 1)
        XCTAssertEqual(Report.start(of: .quarter, containing: april.addingTimeInterval(-1), calendar: calendar), january)
        XCTAssertEqual(Report.start(of: .quarter, containing: april, calendar: calendar), april)
        XCTAssertEqual(Report.shift(january, by: -1, period: .quarter, calendar: calendar), date(2023, 10))
        XCTAssertEqual(Report.start(of: .year, containing: january.addingTimeInterval(-1), calendar: calendar), date(2023, 1))
        let items = [item(1, date(2023, 12, 31)), item(2, january), item(3, april), item(4, date(2025, 1))]
        let quarter = PeriodFigures(items, period: .quarter, start: january, calendar: calendar)
        XCTAssertEqual(quarter.buckets.map(\.outgoing), [Int64(5), 0, 0])
        XCTAssertEqual(quarter.comparison(asOf: .distantFuture)?.previousOutgoing, Int64(5))
        XCTAssertEqual(quarter.end, april)
        let year = PeriodFigures(items, period: .year, start: january, calendar: calendar)
        XCTAssertEqual(year.buckets.count, 12)
        XCTAssertEqual(year.buckets.last?.start, date(2024, 12))
        XCTAssertEqual(year.end, date(2025, 1))
        XCTAssertEqual(year.totals.outgoing, Int64(10))
        XCTAssertEqual(year.comparison(asOf: .distantFuture)?.previousOutgoing, Int64(5))
    }

    func testMonthEndsAndLeapDay() {
        let feb = date(2024, 2)
        let march = date(2024, 3)
        let items = [1, 7, 8, 14, 15, 22, 29].map { item($0, date(2024, 2, $0)) } + [item(30, march)]
        let report = PeriodFigures(items, period: .month, start: feb, calendar: calendar)
        XCTAssertEqual(report.start, feb)
        XCTAssertEqual(report.end, march)
        XCTAssertEqual(report.buckets.map(\.outgoing), [Int64(10), 10, 5, 5, 5])
        XCTAssertEqual(report.buckets.last?.start, date(2024, 2, 29))
        XCTAssertEqual(report.buckets.last?.end, march)
        XCTAssertEqual(PeriodFigures(items, period: .month, start: date(2023, 2), calendar: calendar).buckets.count, 4)
        for month in [3, 4] {
            let end = date(2024, month + 1)
            let last = end.addingTimeInterval(-1)
            let start = Report.start(of: .month, containing: last, calendar: calendar)
            let buckets = PeriodFigures([item(1, last)], period: .month, start: start, calendar: calendar).buckets
            XCTAssertEqual(buckets.last?.start, date(2024, month, 29))
            XCTAssertEqual(buckets.last?.end, end)
            XCTAssertEqual(buckets.last?.outgoing, Int64(5))
        }
    }

    func testExclusionsPreviousIncomeOnlyAndLargestOutgoing() {
        let day = date(2024, 1)
        let prior = day.addingTimeInterval(-1)
        var items = [item(1, prior, review: true), item(2, day, 90, review: true, duplicate: true),
                     item(3, day, nil), item(4, day, 50, nil), item(5, day, 100, .incoming),
                     item(6, day, 60, duplicate: true), item(7, day), item(8, day.addingTimeInterval(1)),
                     item(9, day, 6), item(10, date(2024, 2), 500)]
        let report = PeriodFigures(items, period: .month, start: day, calendar: calendar)
        XCTAssertNil(report.comparison(asOf: .distantFuture)?.previousOutgoing)
        XCTAssertEqual(report.totals.reviewCount, 1)
        XCTAssertEqual(report.totals.duplicateCount, 2)
        XCTAssertEqual(report.totals.net, Int64(84))
        XCTAssertEqual(report.largestOutgoing(limit: 2), [9, 8])
        XCTAssertTrue(report.largestOutgoing(limit: -1).isEmpty)
        items.append(item(11, prior, 20, .incoming))
        XCTAssertEqual(PeriodFigures(items, period: .month, start: day, calendar: calendar).comparison(asOf: .distantFuture)?.previousOutgoing, Int64(0))
    }

    func testTransfersStayInLedgerAndFlagCountsButOutOfEveryTotal() {
        let start = date(2024, 2)
        func transfer(_ id: Int, _ kind: Transfer, _ direction: Direction,
                      review: Bool = false, duplicate: Bool = false) -> LedgerItem<Int> {
            LedgerItem(id: id, date: start, direction: direction, amount: 500,
                       needsReview: review, possibleDuplicate: duplicate, categoryID: "debt", transfer: kind)
        }
        let items = [item(1, start), item(2, start, 7, .incoming),
                     transfer(3, .payDebt, .outgoing), transfer(4, .lend, .outgoing),
                     transfer(5, .borrow, .incoming), transfer(6, .collect, .incoming),
                     transfer(7, .borrow, .incoming, review: true), transfer(8, .lend, .outgoing, duplicate: true),
                     LedgerItem(id: 9, date: date(2024, 1), direction: .outgoing, amount: 99,
                                needsReview: false, possibleDuplicate: false, transfer: .payDebt)]
        XCTAssertFalse(items[0].isTransfer)
        XCTAssertTrue(items[2].isTransfer)
        XCTAssertEqual(Ledger.days(items, calendar: calendar).first?.ids.sorted(), Array(1...8))
        let summary = Ledger.summary(items, month: start, calendar: calendar)
        XCTAssertEqual(summary.incoming, 7)
        XCTAssertEqual(summary.outgoing, 5)
        XCTAssertEqual(summary.reviewCount, 1)
        XCTAssertEqual(summary.duplicateCount, 1)
        let report = PeriodFigures(items, period: .month, start: start, calendar: calendar)
        XCTAssertNil(report.comparison(asOf: .distantFuture)?.previousOutgoing)
        XCTAssertEqual(report.totals.incoming, 7)
        XCTAssertEqual(report.totals.outgoing, 5)
        XCTAssertEqual(report.totals.net, 2)
        XCTAssertEqual(report.buckets.first?.incoming, 7)
        XCTAssertEqual(report.buckets.first?.outgoing, 5)
        XCTAssertEqual(report.totals.reviewCount, 1)
        XCTAssertEqual(report.totals.duplicateCount, 1)
        XCTAssertEqual(report.categories.map(\.amount), [5])
        XCTAssertEqual(report.largestOutgoing(limit: 10), [1])
    }

    func testSaturationIncludingNet() {
        let day = date(2024, 1)
        let items = [item(1, day, .max), item(2, day), item(3, day, .min, .incoming),
                     item(4, date(2023, 12), .max), item(5, date(2023, 12))]
        let report = PeriodFigures(items, period: .month, start: day, calendar: calendar)
        XCTAssertEqual(report.comparison(asOf: .distantFuture)?.previousOutgoing, Int64.max)
        XCTAssertEqual(report.buckets.first?.outgoing, Int64.max)
        XCTAssertEqual(report.totals.outgoing, Int64.max)
        XCTAssertEqual(report.totals.net, Int64.min)
        let income = [item(1, day, .max, .incoming), item(2, day, 1, .incoming), item(3, day, -1)]
        XCTAssertEqual(PeriodFigures(income, period: .month, start: day, calendar: calendar).totals.net, Int64.max)
    }
}
