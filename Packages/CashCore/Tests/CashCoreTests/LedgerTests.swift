import Foundation
import XCTest
import CashCore

final class LedgerTests: XCTestCase {
    private let hcm: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return cal
    }()

    private let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private func utc(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: iso) else {
            preconditionFailure("Invalid ISO-8601 UTC string: \(iso)")
        }
        return date
    }

    private func item(
        _ id: String,
        _ iso: String,
        direction: Direction? = .incoming,
        amount: Int64? = 1_000,
        needsReview: Bool = false,
        possibleDuplicate: Bool = false
    ) -> LedgerItem<String> {
        LedgerItem(
            id: id,
            date: utc(iso),
            direction: direction,
            amount: amount,
            needsReview: needsReview,
            possibleDuplicate: possibleDuplicate
        )
    }

    // MARK: - Summary

    func testSummarySumsIncomingAndOutgoingSeparatelyForTargetMonthOnly() {
        let items = [
            item("nov-in-1", "2026-11-02T03:00:00Z", direction: .incoming, amount: 150_000),
            item("nov-in-2", "2026-11-20T12:00:00Z", direction: .incoming, amount: 45_500),
            item("nov-out-1", "2026-11-05T08:00:00Z", direction: .outgoing, amount: 80_000),
            item("nov-out-2", "2026-11-28T15:00:00Z", direction: .outgoing, amount: 19_500),
            // Different months and same month in a different year must be ignored.
            item("oct-in", "2026-10-15T10:00:00Z", direction: .incoming, amount: 999_000),
            item("dec-out", "2026-12-05T10:00:00Z", direction: .outgoing, amount: 888_000),
            item("prev-year-nov", "2025-11-15T10:00:00Z", direction: .incoming, amount: 777_000)
        ]

        let summary = Ledger.summary(items, month: utc("2026-11-10T00:00:00Z"), calendar: hcm)

        XCTAssertEqual(summary.incoming, 195_500)
        XCTAssertEqual(summary.outgoing, 99_500)
        XCTAssertEqual(summary.reviewCount, 0)
        XCTAssertEqual(summary.duplicateCount, 0)
    }

    func testSummaryExcludesFlaggedAndIncompleteItemsFromTotals() {
        let items = [
            item("ok-in", "2026-11-03T01:00:00Z", direction: .incoming, amount: 100_000),
            item("ok-out", "2026-11-04T01:00:00Z", direction: .outgoing, amount: 40_000),
            item("review-only", "2026-11-05T01:00:00Z", direction: .incoming, amount: 50_000, needsReview: true),
            item("dup-only", "2026-11-06T01:00:00Z", direction: .outgoing, amount: 30_000, possibleDuplicate: true),
            item("both-flags", "2026-11-07T01:00:00Z", direction: .incoming, amount: 20_000,
                 needsReview: true, possibleDuplicate: true),
            item("nil-direction", "2026-11-08T01:00:00Z", direction: nil, amount: 10_000),
            item("nil-amount", "2026-11-09T01:00:00Z", direction: .outgoing, amount: nil),
            item("nil-both", "2026-11-10T01:00:00Z", direction: nil, amount: nil)
        ]

        let summary = Ledger.summary(items, month: utc("2026-11-01T00:00:00Z"), calendar: hcm)

        XCTAssertEqual(summary.incoming, 100_000)
        XCTAssertEqual(summary.outgoing, 40_000)
        XCTAssertEqual(summary.reviewCount, 2)
        XCTAssertEqual(summary.duplicateCount, 2)
    }

    func testSummaryCountsReviewsAndDuplicatesInTargetMonthOnlyIncludingBoth() {
        let items = [
            item("nov-review", "2026-11-05T00:00:00Z", direction: .incoming, amount: 5_000, needsReview: true),
            item("nov-dup", "2026-11-06T00:00:00Z", direction: .outgoing, amount: 5_000, possibleDuplicate: true),
            item("nov-both", "2026-11-07T00:00:00Z", direction: .incoming, amount: 5_000,
                 needsReview: true, possibleDuplicate: true),
            item("nov-review-nil", "2026-11-08T00:00:00Z", direction: nil, amount: nil, needsReview: true),
            // Flagged items outside November 2026 must not be counted.
            item("oct-both", "2026-10-20T00:00:00Z", direction: .incoming, amount: 5_000,
                 needsReview: true, possibleDuplicate: true),
            item("dec-review", "2026-12-02T00:00:00Z", direction: .outgoing, amount: 5_000, needsReview: true),
            item("dec-dup", "2026-12-03T00:00:00Z", direction: .outgoing, amount: 5_000, possibleDuplicate: true)
        ]

        let summary = Ledger.summary(items, month: utc("2026-11-15T00:00:00Z"), calendar: hcm)

        XCTAssertEqual(summary.incoming, 0)
        XCTAssertEqual(summary.outgoing, 0)
        XCTAssertEqual(summary.reviewCount, 3)
        XCTAssertEqual(summary.duplicateCount, 2)
    }

    func testSummarySaturatesIncomingAndOutgoingAtInt64Max() {
        let items = [
            item("in-1", "2026-11-01T00:00:00Z", direction: .incoming, amount: Int64.max - 10),
            item("in-2", "2026-11-02T00:00:00Z", direction: .incoming, amount: 25),
            item("in-3", "2026-11-03T00:00:00Z", direction: .incoming, amount: 500),
            item("out-1", "2026-11-04T00:00:00Z", direction: .outgoing, amount: Int64.max),
            item("out-2", "2026-11-05T00:00:00Z", direction: .outgoing, amount: 1)
        ]

        let summary = Ledger.summary(items, month: utc("2026-11-15T00:00:00Z"), calendar: hcm)

        XCTAssertEqual(summary.incoming, Int64.max)
        XCTAssertEqual(summary.outgoing, Int64.max)
        XCTAssertEqual(summary.reviewCount, 0)
        XCTAssertEqual(summary.duplicateCount, 0)
    }

    // MARK: - Month boundary

    func testMonthBoundaryAsiaHoChiMinhSplitsAt1700UTC() {
        // 2026-11-30T16:59:59Z == 2026-11-30 23:59:59 +07:00 (November)
        // 2026-11-30T17:00:00Z == 2026-12-01 00:00:00 +07:00 (December)
        let novLastSecond = utc("2026-11-30T16:59:59Z")
        let decFirstSecond = utc("2026-11-30T17:00:00Z")

        XCTAssertEqual(Ledger.month(of: novLastSecond, calendar: hcm), utc("2026-10-31T17:00:00Z"))
        XCTAssertEqual(Ledger.month(of: decFirstSecond, calendar: hcm), utc("2026-11-30T17:00:00Z"))

        let items = [
            item("nov-item", "2026-11-30T16:59:59Z", direction: .incoming, amount: 12_000),
            item("nov-rev", "2026-11-30T16:59:59Z", direction: .incoming, amount: 1_000, needsReview: true),
            item("dec-item", "2026-11-30T17:00:00Z", direction: .outgoing, amount: 34_000),
            item("dec-dup", "2026-11-30T17:00:00Z", direction: .outgoing, amount: 1_000, possibleDuplicate: true)
        ]

        let november = Ledger.summary(items, month: novLastSecond, calendar: hcm)
        XCTAssertEqual(november.incoming, 12_000)
        XCTAssertEqual(november.outgoing, 0)
        XCTAssertEqual(november.reviewCount, 1)
        XCTAssertEqual(november.duplicateCount, 0)

        let december = Ledger.summary(items, month: decFirstSecond, calendar: hcm)
        XCTAssertEqual(december.incoming, 0)
        XCTAssertEqual(december.outgoing, 34_000)
        XCTAssertEqual(december.reviewCount, 0)
        XCTAssertEqual(december.duplicateCount, 1)
    }

    func testMonthBoundarySameInstantsAreBothNovemberInUTC() {
        let first = utc("2026-11-30T16:59:59Z")
        let second = utc("2026-11-30T17:00:00Z")

        XCTAssertEqual(Ledger.month(of: first, calendar: utcCalendar), utc("2026-11-01T00:00:00Z"))
        XCTAssertEqual(Ledger.month(of: second, calendar: utcCalendar), utc("2026-11-01T00:00:00Z"))

        let items = [
            item("a", "2026-11-30T16:59:59Z", direction: .incoming, amount: 12_000),
            item("b", "2026-11-30T17:00:00Z", direction: .outgoing, amount: 34_000)
        ]

        let november = Ledger.summary(items, month: utc("2026-11-01T00:00:00Z"), calendar: utcCalendar)
        XCTAssertEqual(november.incoming, 12_000)
        XCTAssertEqual(november.outgoing, 34_000)

        let december = Ledger.summary(items, month: utc("2026-12-01T00:00:00Z"), calendar: utcCalendar)
        XCTAssertEqual(december.incoming, 0)
        XCTAssertEqual(december.outgoing, 0)
    }

    // MARK: - Months

    func testMonthsEmptyListAlwaysContainsCurrentMonth() {
        let result = Ledger.months([], now: utc("2026-11-15T10:00:00Z"), calendar: hcm)

        XCTAssertEqual(result, [utc("2026-10-31T17:00:00Z")])
    }

    func testMonthsDeduplicatesOrdersNewestFirstAndIncludesCurrentMonth() {
        let dates = [
            utc("2026-08-05T00:00:00Z"),
            utc("2026-10-20T00:00:00Z"),
            utc("2026-08-29T10:00:00Z"),
            utc("2026-10-01T00:00:00Z")
        ]

        // Current month (Nov 2026) is not in `dates` and must be inserted.
        let withMissingNow = Ledger.months(dates, now: utc("2026-11-10T00:00:00Z"), calendar: hcm)
        XCTAssertEqual(withMissingNow, [
            utc("2026-10-31T17:00:00Z"), // 2026-11-01 00:00 +07
            utc("2026-09-30T17:00:00Z"), // 2026-10-01 00:00 +07
            utc("2026-07-31T17:00:00Z")  // 2026-08-01 00:00 +07
        ])

        // Current month (Oct 2026) already in `dates` must remain distinct.
        let withExistingNow = Ledger.months(dates, now: utc("2026-10-15T00:00:00Z"), calendar: hcm)
        XCTAssertEqual(withExistingNow, [
            utc("2026-09-30T17:00:00Z"), // 2026-10-01 00:00 +07
            utc("2026-07-31T17:00:00Z")  // 2026-08-01 00:00 +07
        ])
    }

    func testMonthsOrdersCorrectlyAcrossYearBoundary() {
        let dates = [
            utc("2025-12-31T16:59:59Z"), // 2025-12-31 23:59:59 +07 -> Dec 2025
            utc("2026-12-15T00:00:00Z"), // Dec 2026
            utc("2025-12-31T17:00:00Z")  // 2026-01-01 00:00:00 +07 -> Jan 2026
        ]

        let result = Ledger.months(dates, now: utc("2026-12-31T17:00:00Z"), calendar: hcm)

        XCTAssertEqual(result, [
            utc("2026-12-31T17:00:00Z"), // 2027-01-01 00:00 +07
            utc("2026-11-30T17:00:00Z"), // 2026-12-01 00:00 +07
            utc("2025-12-31T17:00:00Z"), // 2026-01-01 00:00 +07
            utc("2025-11-30T17:00:00Z")  // 2025-12-01 00:00 +07
        ])
    }

    // MARK: - Days

    func testDaysEmptyInputReturnsEmptyArray() {
        let days = Ledger.days([LedgerItem<String>](), calendar: hcm)

        XCTAssertTrue(days.isEmpty)
    }

    func testDaysOrdersNewestDayFirstAndNewestIdsFirstFromUnsortedInput() {
        let items = [
            item("d1-early", "2026-11-10T01:00:00Z"),    // Nov 10 08:00 +07
            item("d2-mid", "2026-11-12T05:00:00Z"),      // Nov 12 12:00 +07
            item("d3-only", "2026-11-15T03:00:00Z"),     // Nov 15 10:00 +07
            item("d1-late", "2026-11-10T12:30:00Z"),     // Nov 10 19:30 +07
            item("d2-latest", "2026-11-12T16:00:00Z"),   // Nov 12 23:00 +07
            item("d2-earliest", "2026-11-11T18:00:00Z")  // Nov 12 01:00 +07
        ]

        let days = Ledger.days(items, calendar: hcm)

        XCTAssertEqual(days.map(\.day), [
            utc("2026-11-14T17:00:00Z"), // 2026-11-15 00:00 +07
            utc("2026-11-11T17:00:00Z"), // 2026-11-12 00:00 +07
            utc("2026-11-09T17:00:00Z")  // 2026-11-10 00:00 +07
        ])
        XCTAssertEqual(days.map(\.ids), [
            ["d3-only"],
            ["d2-latest", "d2-mid", "d2-earliest"],
            ["d1-late", "d1-early"]
        ])
    }

    func testDaysSplitsAtLocalMidnightNotUTCMidnight() {
        // In Asia/Ho_Chi_Minh (+07:00):
        //   a = 2026-11-30 23:59:59 +07 -> Nov 30
        //   b = 2026-12-01 00:00:00 +07 -> Dec 01
        //   c = 2026-12-01 06:59:59 +07 -> Dec 01 (before UTC midnight)
        //   d = 2026-12-01 07:00:00 +07 -> Dec 01 (at UTC midnight)
        let items = [
            item("c", "2026-11-30T23:59:59Z"),
            item("a", "2026-11-30T16:59:59Z"),
            item("d", "2026-12-01T00:00:00Z"),
            item("b", "2026-11-30T17:00:00Z")
        ]

        let hcmDays = Ledger.days(items, calendar: hcm)
        XCTAssertEqual(hcmDays.map(\.day), [
            utc("2026-11-30T17:00:00Z"), // 2026-12-01 00:00 +07
            utc("2026-11-29T17:00:00Z")  // 2026-11-30 00:00 +07
        ])
        XCTAssertEqual(hcmDays.map(\.ids), [
            ["d", "c", "b"],
            ["a"]
        ])

        // Same instants split at UTC midnight in a UTC calendar.
        let utcDays = Ledger.days(items, calendar: utcCalendar)
        XCTAssertEqual(utcDays.map(\.day), [
            utc("2026-12-01T00:00:00Z"),
            utc("2026-11-30T00:00:00Z")
        ])
        XCTAssertEqual(utcDays.map(\.ids), [
            ["d"],
            ["c", "b", "a"]
        ])
    }
}
