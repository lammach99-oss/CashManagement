import CashCore
import Foundation
import XCTest

final class MonthlyDateTests: XCTestCase {
    func testDay31ClampsForFebruaryThenReturnsTo31() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        for (year, last) in [(2024, 29), (2025, 28)] {
            let january = try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: 1, day: 31)))
            let february = calendar.monthlyDate(day: 31, in: january, monthOffset: 1)
            XCTAssertEqual(february, calendar.date(from: DateComponents(year: year, month: 2, day: last)))
            XCTAssertEqual(calendar.monthlyDate(day: 31, in: february, monthOffset: 1),
                           calendar.date(from: DateComponents(year: year, month: 3, day: 31)))
            XCTAssertEqual(calendar.monthlyDate(day: 31, in: february, monthOffset: -1), january)
        }
    }
}
