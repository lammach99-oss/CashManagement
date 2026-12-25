import CashCore
import Foundation
import XCTest

final class MissingNoticesTests: XCTestCase {
    private typealias Reading = MissingNotices.Reading
    private typealias Entry = MissingNotices.Entry

    private func date(_ minute: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(minute * 60))
    }

    private func row(_ id: String, _ minute: Int, _ amount: Int64, _ balance: Int64?, repeatFlag: Bool = false) -> Reading {
        Reading(id: id, date: date(minute), amount: amount, balance: balance, isRepeat: repeatFlag)
    }

    func testFirstBalanceIsOnlyABaselineAndUnusableRowsAreSkipped() {
        let first = row("a", 0, 900, 100)
        let last = row("b", 60, -25, 75)
        XCTAssertTrue(MissingNotices.gaps(account: "mist", readings: [first]).isEmpty)
        let rows = [row("early", -20, 30, nil), first, row("repeat", 20, -20, 42, repeatFlag: true),
                    row("unknown", 40, 7, nil), last]
        XCTAssertTrue(MissingNotices.gaps(account: "mist", readings: rows).isEmpty)
        let broken = [first, row("c", 60, 20, 200)]
        XCTAssertTrue(MissingNotices.gaps(account: nil, readings: broken).isEmpty)
        XCTAssertTrue(MissingNotices.gaps(account: "", readings: broken).isEmpty)
    }

    func testSignedDifferenceForEachPairAndStableAccountSpecificIgnoreKey() throws {
        let a = row("a", 0, 10, 100), b = row("b", 30, -10, 70), c = row("c", 60, 20, 110)
        let gaps = MissingNotices.gaps(account: "mist", readings: [c, a, b])
        XCTAssertEqual(gaps.map(\.difference), [-20, 20])
        XCTAssertEqual(gaps.map(\.previousID), ["a", "b"])
        XCTAssertEqual(gaps.map(\.nextID), ["b", "c"])
        let key = try XCTUnwrap(gaps.first?.key)
        XCTAssertNotEqual(key, MissingNotices.gaps(account: "fog", readings: [a, b]).first?.key)
        let extra = [row("before", -30, 10, 90), c, b, a, row("after", 90, 10, 120)]
        XCTAssertEqual(MissingNotices.gaps(account: "mist", readings: extra, ignored: [key]), Array(gaps.dropFirst()))
    }

    func testManualExplanationMustBeOneOrAllBetweenReadingsWithCorrectSign() {
        let pair = [row("a", 0, 30, 100), row("b", 30, 10, 70)]
        func count(_ entries: [Entry]) -> Int {
            MissingNotices.gaps(account: "mist", readings: pair, manual: entries).count
        }
        XCTAssertEqual(count([.init(date: date(5), amount: -40), .init(date: date(7), amount: 10)]), 0)
        XCTAssertEqual(count([.init(date: date(5), amount: -60), .init(date: date(7), amount: 20)]), 0)
        XCTAssertEqual(count([.init(date: date(5), amount: -60), .init(date: date(7), amount: 20),
                              .init(date: date(8), amount: 5)]), 1)
        XCTAssertEqual(count([.init(date: date(-1), amount: -40), .init(date: date(31), amount: -40),
                              .init(date: date(5), amount: 40)]), 1)
    }

    func testLateReadingFillsGapWhetherItOrItsNeighbourWasDelayed() {
        let first = row("a", 0, 10, 100)
        let last = row("c", 60, -10, 130)
        XCTAssertEqual(MissingNotices.gaps(account: "mist", readings: [last, first]).count, 1)
        for minute in [-10, 0, 30, 50, 60, 70] {
            let middle = row("b", minute, 40, 140)
            for rows in [[first, last, middle], [middle, last, first], [last, middle, first]] {
                XCTAssertTrue(MissingNotices.gaps(account: "mist", readings: rows).isEmpty)
            }
        }
        let tooLate = row("b", 71, 40, 140)
        XCTAssertFalse(MissingNotices.gaps(account: "mist", readings: [first, last, tooLate]).isEmpty)
    }

    func testReordersFirstReadingsAndOverlappingWindowsWithBothNeighbours() {
        let reversed = [row("a", 0, 15, 115), row("b", 10, 10, 100)]
        XCTAssertTrue(MissingNotices.gaps(account: "mist", readings: reversed).isEmpty)
        let rows = [row("a", 0, 10, 100), row("c", 8, 20, 130), row("b", 18, 10, 110),
                    row("e", 19, -10, 150), row("d", 27, 30, 160), row("f", 50, 5, 155)]
        XCTAssertTrue(MissingNotices.gaps(account: "mist", readings: rows).isEmpty)
    }

    func testReorderingClosesLocalChainEvenWithAnotherGapAndRepeatedBalance() {
        let rows = [row("a", 0, 10, 100), row("d", 30, 50, 150), row("c", 31, -10, 100),
                    row("b", 32, 10, 110), row("e", 60, 10, 160), row("f", 90, 20, 170)]
        let gaps = MissingNotices.gaps(account: "mist", readings: rows)
        XCTAssertEqual(gaps.map(\.difference), [-10])
        XCTAssertEqual(gaps.map(\.previousID), ["e"])
    }

    func testReorderedIntervalsCanSpendEachManualDebitOnlyOnce() {
        let rows = [row("a", 0, 100, 100), row("b", 3, -3, 75), row("c", 6, -2, 88)]
        let debit = Entry(date: date(4), amount: -10)
        XCTAssertEqual(MissingNotices.gaps(account: "mist", readings: rows, manual: [debit]).map(\.difference), [-10])
        XCTAssertTrue(MissingNotices.gaps(account: "mist", readings: rows, manual: [debit, debit]).isEmpty)
        let split = [Entry(date: date(4), amount: -4), Entry(date: date(5), amount: -6)]
        XCTAssertEqual(MissingNotices.gaps(account: "mist", readings: rows, manual: split).map(\.difference), [-10])
    }

    func testDisconnectedBurstFallsBackToChronologicalGaps() {
        let rows = (10...33).map { row("item-\($0)", 0, 1, Int64($0 - 9) * 10) }
        let gaps = MissingNotices.gaps(account: "mist", readings: rows)
        XCTAssertEqual(gaps.map(\.difference), Array(repeating: 9, count: 23))
        XCTAssertEqual(gaps.first?.previousID, "item-10")
        XCTAssertEqual(gaps.last?.nextID, "item-33")
        let reversed = [row("later", 60, 15, 265), row("earlier", 65, 10, 250)]
        XCTAssertEqual(MissingNotices.gaps(account: "mist", readings: rows + reversed).suffix(2).map(\.difference),
                       [10, -25])
    }

    func testBurstOfDelayedReadingsCanCloseInReverseOrder() {
        let rows = (1...24).map { index in
            row("item-\(index)", 0, 1, Int64(25 - index))
        }
        XCTAssertTrue(MissingNotices.gaps(account: "mist", readings: rows).isEmpty)
        let later = rows + [row("later", 60, 1, 40)]
        XCTAssertEqual(MissingNotices.gaps(account: "mist", readings: later).map(\.difference), [15])
    }
}
