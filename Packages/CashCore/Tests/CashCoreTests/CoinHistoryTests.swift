import CashCore
import Foundation
import XCTest

final class CoinHistoryTests: XCTestCase {
    func testOnlyCompletedMidnightPricesCloseThePreviousVietnameseDay() throws {
        let midnight = Date(timeIntervalSince1970: 1_704_067_200) // 1 Jan 2024 UTC
        let reply = Data("""
        {"prices":[[1704153600000,0.00000001234567890123456789],
                   [1704067200001,99],[1704067200000,1.25],[1704240000000,7],
                   [1704153600000,8],[1704157200000,5]],"total_volumes":[]}
        """.utf8)
        let calendar = Prices.calendar
        let first = calendar.date(from: DateComponents(year: 2023, month: 12, day: 31))!
        let second = calendar.date(from: DateComponents(year: 2024, month: 1, day: 1))!
        let now = midnight.addingTimeInterval(86_400)
        let tiny = try XCTUnwrap(Decimal(string: "0.00000001234567890123456789"))
        XCTAssertEqual(CoinHistory.lastCompleted(at: now.addingTimeInterval(-1800)), first)
        XCTAssertEqual(CoinHistory.lastCompleted(at: now), second)
        XCTAssertEqual(CoinHistory.lastCompleted(at: now.addingTimeInterval(3600)), second)
        XCTAssertEqual(try CoinHistory.days(reply, through: now), [
            CoinDay(day: first, vnd: Decimal(5) / 4), CoinDay(day: second, vnd: tiny)
        ])
        XCTAssertEqual(try CoinHistory.days(reply, through: now.addingTimeInterval(-1)).map(\.day), [first])
    }

    func testInvalidPointsAreLocalButABrokenEnvelopeThrows() throws {
        let reply = Data("""
        {"prices":[[1704067200000,1],false,null,{},[],[1],["1704153600000",2],
                   [1704153600000,"3"],[1704153600000,true],[1704153600000,null],
                   [1704153600000,3,4],[1704153600000,0],[1704153600000,-1],
                   [0,3],[-86400000,3],[1704240000000,2e-9]]}
        """.utf8)
        let days = try CoinHistory.days(reply, through: Date(timeIntervalSince1970: 1_704_240_000))
        XCTAssertEqual(days.map(\.vnd), [1, Decimal(2) / 1_000_000_000])
        XCTAssertThrowsError(try CoinHistory.days(Data("{}".utf8), through: .distantFuture))
    }
}
