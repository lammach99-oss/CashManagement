import CashCore
import Foundation
import XCTest

final class ChartTests: XCTestCase {
    func testRoundedAmounts() {
        let examples: [(Int64, String)] = [
            (0, "0"), (500, "500"), (1_000, "1k"), (-1_250, "1,3k"),
            (85_400, "85k"), (999_499, "999k"), (999_500, "1tr"),
            (1_250_000, "1,3tr"), (9_950_000, "10tr"), (12_400_000, "12tr"),
            (999_500_000, "1 tỷ"), (1_250_000_000, "1,3 tỷ"), (12_400_000_000, "12 tỷ"),
            (.max, "9223372037 tỷ"), (.min, "9223372037 tỷ")
        ]
        for (amount, expected) in examples {
            XCTAssertEqual(MonthStrip.shortAmount(amount), expected)
        }
    }

    func testMonthEndAndOpeningDay() {
        var days = [Int64](repeating: 0, count: 29)
        XCTAssertEqual(MonthStrip(outgoing: days, today: nil).count, 29)
        XCTAssertEqual(MonthStrip(outgoing: days, today: nil).openingDay, 29)
        XCTAssertEqual(MonthStrip(outgoing: days, today: 3).count, 10)
        XCTAssertEqual(MonthStrip(outgoing: days, today: 3).openingDay, 3)
        XCTAssertEqual(MonthStrip(outgoing: days, today: 18).count, 18)
        days[23] = 1
        let strip = MonthStrip(outgoing: days, today: 18)
        XCTAssertEqual(strip.count, 24)
        XCTAssertEqual(strip.openingDay, 18)
    }
}

final class AllocationTests: XCTestCase {
    private struct Card: AllocationAsset {
        let id: Int
        let amount: Int64
        let percent: Int
        var updatedAt: Date? = Date()
    }

    func testAllocationSharesRemainAvailableIndependentlyOfAmountDisplay() {
        let shares = Portfolio.percents([150, 50])
        let ring = Allocation([Card(id: 1, amount: 150, percent: shares[0]), Card(id: 2, amount: 50, percent: shares[1])])
        XCTAssertEqual(ring.slices.map(\.percentText), ["75%", "25%"])
    }

    func testEligibilityStableOrderAndSelection() {
        let a = Card(id: 1, amount: 25, percent: 25)
        let b = Card(id: 2, amount: 25, percent: 25)
        let c = Card(id: 3, amount: 50, percent: 50)
        let ignored = [Card(id: 4, amount: 100, percent: 0, updatedAt: nil),
                       Card(id: 5, amount: 0, percent: 0), Card(id: 6, amount: -1, percent: 0)]
        XCTAssertTrue(Allocation(ignored).slices.isEmpty)
        var ring = Allocation([b, c, a] + ignored)
        XCTAssertEqual(ring.slices.compactMap { $0.asset?.id }, [3, 2, 1])
        XCTAssertEqual(ring.center?.asset?.id, 3)
        ring.toggle(.card(2))
        XCTAssertEqual(ring.center?.asset?.id, 2)
        ring.toggle(.card(2))
        XCTAssertNil(ring.selected)
        XCTAssertEqual(ring.center?.asset?.id, 3)
    }

    func testFoldUsesCardPercentsAndAmountFractions() {
        var cards = (1...6).map { Card(id: $0, amount: 10, percent: 16) }
        XCTAssertEqual(Allocation(cards).slices.last?.asset?.id, 6)
        cards.append(Card(id: 7, amount: 1, percent: 0))
        var ring = Allocation(cards)
        XCTAssertEqual(ring.slices.count, 6)
        XCTAssertEqual(ring.slices.last?.id, .other)
        XCTAssertEqual(ring.slices.last?.percent, 16)
        XCTAssertEqual(ring.slices.last!.fraction, 11.0 / 61, accuracy: 1e-12)
        ring.toggle(.other)
        XCTAssertEqual(ring.center?.id, .other)
        XCTAssertEqual(ring.center?.percentText, "16%")
        ring.toggle(.card(1))
        XCTAssertEqual(ring.selected, .card(1))
        cards = (1...5).map { Card(id: $0, amount: 197_800, percent: 20) }
        cards += [6, 7].map { Card(id: $0, amount: 5_500, percent: 0) }
        XCTAssertEqual(Allocation(cards).slices.last?.percentText, "1%")
        cards[5] = Card(id: 6, amount: 1, percent: 0)
        XCTAssertEqual(Allocation(cards).slices.last?.percentText, "<1%")
    }

    func testClockwiseHitAndBounds() {
        let a = Card(id: 1, amount: .max, percent: 50)
        let b = Card(id: 2, amount: .max, percent: 50)
        let ring = Allocation([a, b])
        XCTAssertEqual(ring.hit(x: 0, y: -58), .card(1))
        XCTAssertEqual(ring.hit(x: 58, y: 0), .card(1))
        XCTAssertEqual(ring.hit(x: -58, y: 0), .card(2))
        XCTAssertEqual(ring.hit(x: 0, y: 58), .card(2))
        XCTAssertNil(ring.hit(x: 0, y: 0))
        XCTAssertNil(ring.hit(x: 0, y: 39))
        XCTAssertEqual(ring.hit(x: 0, y: 41), .card(2))
        XCTAssertNil(ring.hit(x: 0, y: 67))
        XCTAssertEqual(ring.hit(x: -0.1, y: -58), .card(2))
        XCTAssertEqual(Allocation([a]).hit(x: -0.1, y: -58), .card(1))
    }
}
