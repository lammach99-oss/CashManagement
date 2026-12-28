@testable import CashCore
import Foundation
import XCTest

final class PortfolioTests: XCTestCase {
    // The balance shown on the bank card must not change with the faster timeline.
    func testBankBalanceMatchesThePlainRule() {
        typealias Row = (account: String?, balance: Int64, amount: Int64?, date: Date)
        func plain(_ rows: [Row]) -> BankBalance? {
            func last(_ rows: [Row]) -> Row? { rows.max(by: { $0.date < $1.date }) }
            var parts = [BankBalance]()
            for (account, group) in Dictionary(grouping: rows, by: \.account) {
                guard let account, let latest = last(group) else { continue }
                var balance = latest.balance
                if !account.trimmingCharacters(in: .whitespaces).isEmpty {
                    let recent = group.filter { latest.date.timeIntervalSince($0.date) <= MissingNotices.reorderWindow }
                    let ends = recent.filter { (end: Row) -> Bool in
                        !recent.contains { (next: Row) -> Bool in
                            guard let amount = next.amount, amount != 0 else { return false }
                            return end.balance + amount == next.balance
                        }
                    }
                    if ends.count == 1 { balance = ends[0].balance }
                }
                parts.append(BankBalance(amount: balance, date: latest.date))
            }
            if let date = parts.map(\.date).max() {
                return BankBalance(amount: parts.reduce(0) { $0 + $1.amount }, date: date)
            }
            return last(rows).map { BankBalance(amount: $0.balance, date: $0.date) }
        }
        var random = SystemRandomNumberGenerator()
        for _ in 0..<3_000 {
            var rows = [Row]()
            var seconds = 0.0
            for _ in 0..<Int.random(in: 1...9, using: &random) {
                seconds += Double([1, 60, 400, 2_000].randomElement(using: &random)!)
                rows.append((["A", "B", " ", nil].randomElement(using: &random)!, Int64.random(in: 1...5, using: &random) * 10,
                             [nil, 0, -10, 10, 20, -30].randomElement(using: &random)!, Date(timeIntervalSince1970: seconds)))
            }
            let readings = rows.shuffled(using: &random).map {
                BalanceReading(account: $0.account, balance: $0.balance, date: $0.date, amount: $0.amount)
            }
            XCTAssertEqual(Portfolio.bankBalance(readings), plain(rows), "\(rows)")
        }
    }

    func testBankDaysCarryQuietAccounts() {
        let day = Prices.calendar.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
        let next = day.addingTimeInterval(86_400)
        let rows = [BalanceReading(account: "A", balance: 110, date: next),
                    BalanceReading(account: "B", balance: 200, date: day),
                    BalanceReading(account: "A", balance: 100, date: day),
                    BalanceReading(account: nil, balance: 500, date: next)]
        let history = AssetPerformance(changes: [], bank: rows, range: .all, today: next)
        XCTAssertEqual(history.points.map(\.value), [300, 310])
    }

    func testTotalSaturatesAtBothLimits() {
        XCTAssertEqual(Portfolio.total([]), 0)
        XCTAssertEqual(Portfolio.total([12, -3, 4]), 13)
        XCTAssertEqual(Portfolio.total([.max, 1]), .max)
        XCTAssertEqual(Portfolio.total([.min, -1]), .min)
    }

    func testPercentsIgnoreNegativeAmountsAndHandleZeroTotal() {
        XCTAssertEqual(Portfolio.percents([]), [])
        XCTAssertEqual(Portfolio.percents([0, .min, 0]), [0, 0, 0])
        XCTAssertEqual(Portfolio.percents([0, -3, 2, 1]), [0, 0, 67, 33])
    }

    func testLargestRemaindersWinThenEarlierIndices() {
        XCTAssertEqual(Portfolio.percents([1, 2, 3]), [17, 33, 50])
        XCTAssertEqual(Portfolio.percents([1, 1, 1]), [34, 33, 33])
        XCTAssertEqual(Portfolio.percents([1, 1, 1, 1, 1, 1]), [17, 17, 17, 17, 16, 16])
        let tinyShares = Portfolio.percents(Array(repeating: 1, count: 101))
        XCTAssertEqual(tinyShares.reduce(0, +), 100)
        XCTAssertEqual(tinyShares.last, 0)
    }

    func testPercentsStayExactBeyondInt64EvenOneDongApart() {
        XCTAssertEqual(Portfolio.percents([.max]), [100])
        XCTAssertEqual(Portfolio.percents([.max, .max, 1]), [50, 50, 0])
        XCTAssertEqual(Portfolio.percents([Int64.max - 1, Int64.max - 1, Int64.max]), [33, 33, 34])
    }

    func testBankUsesNewestPerAccountAndIgnoresNewerAnonymousReading() {
        let older = BalanceReading(account: "1234", balance: 200, date: Date(timeIntervalSince1970: 1))
        let other = BalanceReading(account: "5678", balance: 300, date: Date(timeIntervalSince1970: 2))
        let latest = BalanceReading(account: "1234", balance: 0, date: Date(timeIntervalSince1970: 3))
        let unknown = BalanceReading(account: nil, balance: 900, date: Date(timeIntervalSince1970: 4))

        let balance = Portfolio.bankBalance([unknown, latest, other, older])
        XCTAssertEqual(balance?.amount, 300)
        XCTAssertEqual(balance?.date, latest.date)
        XCTAssertEqual(Portfolio.bankBalance([older, other, latest, unknown]), balance)
        let afterDeletion = Portfolio.bankBalance([unknown, other, older])
        XCTAssertEqual(afterDeletion?.amount, 500)
        XCTAssertEqual(afterDeletion?.date, other.date)
    }

    func testBankFallsBackToJustTheNewestAnonymousReading() {
        XCTAssertNil(Portfolio.bankBalance([]))
        let first = BalanceReading(account: nil, balance: 8, date: .distantPast)
        let last = BalanceReading(account: nil, balance: 0, date: .distantFuture)
        let balance = Portfolio.bankBalance([last, first])
        XCTAssertEqual(balance?.amount, 0)
        XCTAssertEqual(balance?.date, last.date)
    }

    func testBankSaturatesAcrossAccounts() {
        let a = BalanceReading(account: "1234", balance: .max, date: .distantPast)
        let b = BalanceReading(account: "5678", balance: 1, date: .distantFuture)
        XCTAssertEqual(Portfolio.bankBalance([a, b])?.amount, Int64.max)
    }

    func testSetAddAndSubtractCheckTheResultInclusively() {
        let limit = Portfolio.maximumAmount
        XCTAssertEqual(limit, 999_999_999_999)
        XCTAssertEqual(Portfolio.result(current: .max, entry: limit, mode: .set), limit)
        XCTAssertEqual(Portfolio.result(current: 42, entry: 0, mode: .set), 0)
        XCTAssertEqual(Portfolio.result(current: limit - 1, entry: 1, mode: .add), limit)
        XCTAssertEqual(Portfolio.result(current: 42, entry: 42, mode: .subtract), 0)
        XCTAssertEqual(Portfolio.result(current: .max, entry: .max, mode: .subtract), 0)
        XCTAssertEqual(Portfolio.result(current: 42, entry: 2, mode: .subtract), 40)
        XCTAssertNil(Portfolio.result(current: 0, entry: limit + 1, mode: .set))
        XCTAssertNil(Portfolio.result(current: limit, entry: 1, mode: .add))
        XCTAssertNil(Portfolio.result(current: 0, entry: 1, mode: .subtract))
        XCTAssertNil(Portfolio.result(current: .max, entry: 1, mode: .add))
        XCTAssertNil(Portfolio.result(current: .min, entry: 1, mode: .subtract))
        for mode in EntryMode.allCases {
            XCTAssertNil(Portfolio.result(current: 10, entry: -1, mode: mode))
        }
    }

    func testEmptyZeroAndDeletingOneDigitAtATime() {
        var entry = AmountEntry()
        XCTAssertNil(entry.value)
        entry.deleteLast()
        XCTAssertNil(entry.value)
        entry.append("000")
        XCTAssertEqual(entry.value, 0)
        entry.deleteLast()
        XCTAssertNil(entry.value)
        entry.append("0")
        XCTAssertEqual(entry.value, 0)
        entry.append("7")
        entry.append("000")
        XCTAssertEqual(entry.value, 7_000)
        entry.deleteLast()
        XCTAssertEqual(entry.value, 700)
        entry.deleteLast()
        entry.deleteLast()
        XCTAssertEqual(entry.value, 7)
        entry.deleteLast()
        XCTAssertNil(entry.value)
    }

    func testKeypadIgnoresInvalidAndOversizedPressesInFull() {
        var entry = AmountEntry()
        for key in ["", "12", "00", "-1", "a"] { entry.append(key) }
        XCTAssertNil(entry.value)
        for _ in 0..<10 { entry.append("9") }
        entry.append("000")
        XCTAssertEqual(entry.value, 9_999_999_999)
        entry.append("9")
        entry.append("9")
        XCTAssertEqual(entry.value, Portfolio.maximumAmount)
        entry.append("1")
        entry.append("000")
        XCTAssertEqual(entry.value, Portfolio.maximumAmount)
    }
}
