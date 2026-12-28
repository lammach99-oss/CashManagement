import CashCore
import Foundation
import XCTest

final class PeriodFiguresTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return calendar
    }

    private func date(_ month: Int, _ day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
    }

    private func row(_ id: String, _ amount: Int64?, _ direction: Direction? = .incoming,
                     at time: Date? = nil, category: String? = nil, credit: CreditKind? = nil,
                     transfer: Transfer? = nil, duplicate: Bool = false, review: Bool = false) -> LedgerItem<String> {
        LedgerItem(id: id, date: time ?? date(2), direction: direction, amount: amount,
                   needsReview: review, possibleDuplicate: duplicate, categoryID: category,
                   transfer: transfer, creditKind: credit)
    }

    func testZeroNetWeekIsCountedButTransfersAndExcludedRowsAreNot() {
        let rows = [row("buy", 50, .outgoing), row("refund", 50, category: "hoan-tien"),
                    row("move", 50, at: date(2, 8), transfer: .collect),
                    row("duplicate", 50, at: date(2, 15), duplicate: true)]
        let weeks = PeriodFigures(rows, period: .month, start: date(2), calendar: calendar).buckets
        XCTAssertEqual(weeks.map(\.hasCountedItems), [true, false, false, false])
        XCTAssertEqual(weeks.first?.incoming, 0)
        XCTAssertEqual(weeks.first?.outgoing, 0)
    }

    // Same local month boundary and amounts as Code.test.js.
    func testRefundsOffsetSpendingWithinEachPeriod() throws {
        let feb = date(2)
        let rows = [
            row("jan", 100, .outgoing, at: feb.addingTimeInterval(-1)),
            row("pay", 200, category: "luong"),
            row("meal", 40, .outgoing, category: "an-uong"),
            row("other", 10, .outgoing),
            row("refund", 30, category: "hoan-tien"),
            row("card", 40, credit: .card),
            row("repeat", 80, category: "hoan-tien", duplicate: true),
            row("move", 90, transfer: .collect)
        ]
        let report = PeriodFigures(rows, period: .month, start: feb, calendar: calendar)
        let totals = report.totals
        XCTAssertEqual(totals.incoming, 220)
        XCTAssertEqual(totals.outgoing, 0)
        XCTAssertEqual(totals.refunds, 70)
        XCTAssertEqual(totals.net, 220)
        XCTAssertEqual(totals.duplicateCount, 1)
        XCTAssertEqual(report.categories.map(\.amount), [40, 10])
        XCTAssertEqual(report.categories.map(\.percent), [80, 20])
        XCTAssertEqual(report.categories.last?.ids, ["other"])
        XCTAssertEqual(report.largestOutgoing(limit: 5), ["meal", "other"])
        XCTAssertEqual(report.buckets.first?.incoming, 220)
        XCTAssertEqual(report.chartBuckets.first?.outgoing, 0)
        let grid = MonthGrid.make(rows, month: feb, now: feb, calendar: calendar)
        XCTAssertEqual(grid.summary, totals)
        XCTAssertEqual(grid.cell(for: feb)?.incoming, 220)
        XCTAssertEqual(grid.cell(for: feb)?.outgoing, 0)
        XCTAssertEqual(Ledger.days(rows, calendar: calendar).first?.net, totals.net)
        XCTAssertEqual(Ledger.summary(rows, month: feb, calendar: calendar), totals)
        XCTAssertEqual(Ledger.summary(rows, month: date(1), calendar: calendar).outgoing, 100)
        for period in [ReportPeriod.quarter, .year] {
            let wider = PeriodFigures(rows, period: period, start: date(1), calendar: calendar)
            XCTAssertEqual(wider.totals.incoming, 200)
            XCTAssertEqual(wider.totals.outgoing, 80)
            XCTAssertEqual(wider.totals.net, 120)
            XCTAssertEqual(wider.buckets[1].incoming, 220)
        }
        let exported = SheetNotice(id: "card", bank: "Nhập tay", item: rows[5], memo: nil)
        let data = try JSONEncoder().encode(exported)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(fields["category"] as? String, "Hoàn tiền")
        XCTAssertEqual(fields["direction"] as? String, "incoming")
    }

    func testOnlyCountedIncomingRefundsOffsetSpending() {
        for item in [row("amount", nil), row("direction", 1, nil), row("duplicate", 1, duplicate: true),
                     row("review", 1, review: true), row("transfer", 1, credit: .card, transfer: .borrow)] {
            XCTAssertFalse(item.isCounted)
            XCTAssertFalse(item.isRefund)
        }
        XCTAssertTrue(row("card", 1, credit: .card).isRefund)
        XCTAssertFalse(row("cash", 1).isRefund)
        XCTAssertFalse(row("loan", 1, credit: .loan).isRefund)
        XCTAssertFalse(row("purchase", 1, .outgoing, credit: .card).isRefund)
        XCTAssertFalse(row("salary", 1, category: "luong", credit: .card).isRefund)
        let rows = [row("a", .max, .outgoing), row("b", 5, .outgoing),
                    row("c", 10, category: "hoan-tien")]
        let totals = Ledger.summary(rows, month: date(2), calendar: calendar)
        XCTAssertEqual(totals.outgoing, Int64.max - 5)
        XCTAssertEqual(totals.incoming, 0)
        XCTAssertEqual(totals.net, -(Int64.max - 5))
    }

    func testEndOfMarchComparesWithTheWholeOfFebruary() throws {
        let rows = [
            row("feb", 90, .outgoing, at: date(2, 28)),
            row("start", 50, .outgoing, at: date(3)),
            row("refund", 10, at: date(3, 28), category: "hoan-tien"),
            row("extra", 100, .outgoing, at: date(3, 29)),
            row("future", 200, .outgoing, at: date(3, 31))
        ]
        let march = PeriodFigures(rows, period: .month, start: date(3), calendar: calendar)
        let comparison = try XCTUnwrap(march.comparison(asOf: date(3, 30)))
        XCTAssertNil(comparison.days)
        XCTAssertEqual(comparison.previousOutgoing, 90)
        XCTAssertEqual(comparison.outgoing, 140)
        XCTAssertEqual(march.totals.outgoing, 340)
        XCTAssertNil(march.comparison(asOf: date(3, 25)))
        let finished = try XCTUnwrap(march.comparison(asOf: date(4)))
        XCTAssertNil(finished.days)
        XCTAssertEqual(finished.difference, 250)
    }

    func testRunningComparisonIncludesDay25AndExcludesDay26OnBothSides() throws {
        let rows = [
            row("nov", 60, .outgoing, at: date(11, 25)),
            row("nov-later", 100, .outgoing, at: date(11, 26)),
            row("dec", 40, .outgoing, at: date(12, 25)),
            row("dec-later", 500, .outgoing, at: date(12, 26))
        ]
        let figures = PeriodFigures(rows, period: .month, start: date(12), calendar: calendar)
        let comparison = try XCTUnwrap(figures.comparison(asOf: date(12, 25)))
        XCTAssertEqual(comparison.previousStart, date(11))
        XCTAssertEqual(comparison.days, 25)
        XCTAssertEqual(comparison.previousOutgoing, 60)
        XCTAssertEqual(comparison.outgoing, 40)
    }

    func testRunningQuarterAndYearIncludeTheEntireLocalDay() throws {
        let rows = [
            row("jan", 10, .outgoing, at: date(1, 2).addingTimeInterval(-1)),
            row("jan2", 20, .outgoing, at: date(1, 2)),
            row("apr", 30, .outgoing, at: date(4)),
            row("apr2", 40, .outgoing, at: date(4, 2))
        ]
        let quarter = PeriodFigures(rows, period: .quarter, start: date(4), calendar: calendar)
        let comparison = try XCTUnwrap(quarter.comparison(asOf: date(4)))
        XCTAssertEqual(comparison.days, 1)
        XCTAssertEqual(comparison.previousOutgoing, 10)
        let nextYear = Report.shift(date(1), by: 1, period: .year, calendar: calendar)
        let year = PeriodFigures(rows, period: .year, start: nextYear, calendar: calendar)
        XCTAssertEqual(year.comparison(asOf: nextYear)?.difference, -10)
    }

    func testTotalAndCategoryBudgetsUseExactThresholds() throws {
        let rows = [row("food", 800, .outgoing, category: "an-uong"), row("other", 250, .outgoing),
                    row("refund", 50, category: "hoan-tien"), row("debt", 100, .outgoing, transfer: .lend)]
        let figures = PeriodFigures(rows, period: .month, start: date(2), calendar: calendar)
        let total = try XCTUnwrap(figures.budget(limit: 1_000))
        XCTAssertEqual(total.spent, 1_000)
        XCTAssertEqual(total.limit, 1_000)
        XCTAssertEqual(total.percent, 100)
        XCTAssertEqual(total.level, .near)
        XCTAssertEqual(figures.budget(limit: 999)?.level, .over)
        XCTAssertEqual(figures.budget(limit: 1_001)?.level, .near)
        XCTAssertEqual(figures.budget(limit: 800)?.percent, 125)
        let food = try XCTUnwrap(figures.budget(limit: 1_000, categoryID: "an-uong"))
        XCTAssertEqual(food.spent, 800)
        XCTAssertEqual(food.percent, 80)
        XCTAssertEqual(food.level, .near)
        XCTAssertEqual(figures.budget(limit: 1_001, categoryID: "an-uong")?.level, .ok)
        XCTAssertEqual(figures.budget(limit: 1_000, categoryID: "di-lai")?.spent, 0)
        XCTAssertEqual(figures.budget(limit: 249, categoryID: nil)?.level, .over)
        XCTAssertNil(figures.budget(limit: 0))
        let huge = PeriodFigures([row("big", .max, .outgoing)], period: .month, start: date(2), calendar: calendar)
        XCTAssertEqual(huge.budget(limit: .max)?.percent, 100)
        XCTAssertEqual(huge.budget(limit: 1)?.percent, Int.max)
    }
}
