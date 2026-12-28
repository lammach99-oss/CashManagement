import CashCore
import Foundation
import XCTest

final class AssetPerformanceTests: XCTestCase {
    private let first = Prices.calendar.date(from: DateComponents(year: 2024, month: 1, day: 1))!

    private func date(_ day: Int, hour: Int = 0) -> Date {
        first.addingTimeInterval(TimeInterval((day - 1) * 86_400 + hour * 3_600))
    }

    private func flow(_ day: Int, _ amount: Int64, hour: Int = 0) -> MoneyFlow {
        MoneyFlow(date: date(day, hour: hour), amount: amount)
    }

    private func typed(_ day: Int, _ amount: Int64, hour: Int = 0, moved: Int64 = 0, before: Int64? = nil) -> AssetChange {
        AssetChange(date: date(day, hour: hour), state: .typed(amount), moved: moved, before: before)
    }

    func testWithdrawalBeforeAnotherReadingSameDayOrTomorrow() {
        for next in [2, 3] {
            let changes = [typed(1, 100), typed(2, 200, hour: 9), typed(next, 150, hour: 18, before: 150)]
            let book = AssetPerformance(changes: changes, postings: [flow(2, -50, hour: 12)],
                                        opening: flow(1, 80), range: .all, today: date(3))
            XCTAssertEqual(book.summary.capital, 60)
            XCTAssertEqual(book.summary.profit, 90)
            XCTAssertEqual(book.summary.roi, 150)
            XCTAssertEqual(book.days.map(\.gain), [0, 100, 0])
        }
    }

    private func coins(_ day: Int, _ count: Decimal, hour: Int = 0, moved: Int64 = 0,
                       before: Int64? = nil, sale: AssetChange.Sale? = nil) -> AssetChange {
        AssetChange(date: date(day, hour: hour), state: .holdings([.coin(id: "a", quantity: count)]),
                    moved: moved, before: before, sale: sale)
    }

    private func live(_ day: Int, _ price: Decimal) -> [String: CoinPrice] {
        ["a": CoinPrice(vnd: price, date: date(day))]
    }

    func testCorrectionsNeverBecomeReturnsIncludingAcrossLaterReadings() {
        for amount: Int64 in [20, 10, 0] {
            let entries = amount == 0 ? [] : [flow(2, -amount)]
            let book = AssetPerformance(changes: [typed(1, 100)], postings: entries, opening: flow(1, 80),
                                        range: .all, today: date(3))
            XCTAssertEqual(book.points.map(\.value), [100, 100 - amount, 100 - amount])
            XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
            XCTAssertEqual(book.summary.capital, 80 - amount * 4 / 5)
            let fixed = AssetPerformance(changes: [typed(1, 100), typed(3, 80, before: 80)],
                                         postings: entries, range: .all, today: date(3))
            XCTAssertEqual(fixed.points.map(\.value), [100, 100 - amount, 80])
            XCTAssertEqual(fixed.days.map(\.gain), [0, 0, 0])
        }
    }

    func testPostingsBeforeTheFirstReadingInventNoReturn() {
        for (amount, reading) in [(20, 120), (-20, 80)] as [(Int64, Int64)] {
            let book = AssetPerformance(changes: [typed(2, reading, hour: 9)], postings: [flow(1, amount), flow(3, 5)],
                                        range: .all, today: date(3))
            XCTAssertEqual(book.points.map(\.value), [reading, reading + 5])
            XCTAssertEqual(book.days.map(\.gain), [0, 0])
        }
    }

    func testDeletingACoveredPostingChangesNeitherProfitNorGain() {
        for amount: Int64 in [20, -20] {
            let changes = [typed(1, 100), typed(3, 100 + amount, before: 100 + amount)]
            let results = [[flow(2, amount)], []].map {
                AssetPerformance(changes: changes, postings: $0, opening: flow(1, 100), range: .all, today: date(3))
            }
            for book in results {
                XCTAssertEqual(book.summary, results[0].summary)
                XCTAssertEqual(book.summary.capital, 100 + amount)
                XCTAssertEqual(book.summary.profit, 0)
                XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
            }
        }
    }

    func testCapitalOfAnEmptyCardIsReplacedByTheFirstDepositOnAnyDay() {
        for next in [1, 2] {
            let changes = [typed(1, 0), typed(next, 50, hour: 12, moved: 50, before: 0)]
            let book = AssetPerformance(changes: changes, opening: flow(1, 80, hour: 9), range: .all, today: date(2, hour: 20))
            XCTAssertEqual(book.summary.capital, 50)
            XCTAssertEqual(book.summary.profit, 0)
        }
    }

    func testCapitalTypedAfterACoveredPostingDoesNotCountItAgain() {
        let changes = [typed(1, 100), typed(3, 120, before: 120)]
        for entries in [[flow(2, 20)], []] {
            let book = AssetPerformance(changes: changes, postings: entries, opening: flow(2, 120, hour: 9),
                                        openingBalance: 120, range: .all, today: date(3))
            XCTAssertEqual(book.summary.capital, 120)
            XCTAssertEqual(book.summary.profit, 0)
            XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
        }
    }

    func testOvernightEmptyReplayKeepsTheTypedCapital() {
        let changes = [typed(1, 0), typed(2, 100, before: 100)]
        for entries in [[flow(1, 100, hour: 8)], []] {
            let book = AssetPerformance(changes: changes, postings: entries, opening: flow(1, 100, hour: 9),
                                        openingBalance: 100, range: .all, today: date(3))
            XCTAssertEqual(book.summary.capital, 100)
            XCTAssertEqual(book.summary.profit, 0)
        }
        let deleted = AssetPerformance(changes: Array(changes.prefix(1)), opening: flow(1, 100, hour: 9),
                                       openingBalance: 100, range: .all, today: date(3))
        XCTAssertEqual(deleted.summary.capital, 0)
        XCTAssertEqual(deleted.summary.profit, 0)
    }

    func testEntryDeletedRightAfterTheCapitalWasTypedIsGoneForLaterMovements() {
        let cases: [(start: Int64, seen: Int64, next: Int64, left: Int64)] = [(0, 100, 50, 50), (100, 200, -50, 50)]
        for item in cases {
            for confirmed in [false, true] {
                let reading = confirmed ? [typed(3, item.left, before: item.left)] : []
                let book = AssetPerformance(changes: [typed(1, item.start)] + reading, postings: [flow(2, item.next)],
                                            opening: flow(1, 100, hour: 9), openingBalance: item.seen,
                                            range: .all, today: date(4))
                XCTAssertEqual(book.summary.value, 50)
                XCTAssertEqual(book.summary.capital, 50)
                XCTAssertEqual(book.summary.profit, 0)
            }
        }
    }

    // Once a later reading covers a deposit, deleting that deposit must change neither capital nor total gain.
    func testDeletingAnyCoveredDepositKeepsCapitalAndGain() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            var changes = [typed(1, Int64.random(in: 0...2, using: &random) * 50)]
            var entries = [MoneyFlow]()
            var balance = changes[0].state == .typed(0) ? Int64(0) : { if case .typed(let x) = changes[0].state { return x }; return 0 }()
            var opening: (MoneyFlow, Int64)?
            var log = [String]()
            for step in 1...8 {
                let time = date(1).addingTimeInterval(Double(step) * 5 * 3_600)
                let kind = Int.random(in: 0...3, using: &random)
                if kind == 0 || (step == 8 && opening == nil) {
                    guard opening == nil else { continue }
                    opening = (MoneyFlow(date: time, amount: 70), balance)
                    log.append("\(step) opening")
                } else if kind == 1 {
                    entries.append(MoneyFlow(date: time, amount: 30))
                    balance += 30
                    log.append("\(step) +30")
                } else {
                    let next = kind == 2 ? balance : balance + 11
                    changes.append(AssetChange(date: time, state: .typed(next), before: balance))
                    balance = next
                    log.append("\(step) reads \(next)")
                }
            }
            guard let opening, let last = changes.last?.date else { continue }
            func book(_ rows: [MoneyFlow]) -> AssetPerformance {
                AssetPerformance(changes: changes, postings: rows, opening: opening.0, openingBalance: opening.1,
                                 range: .all, today: date(4))
            }
            let full = book(entries)
            for index in entries.indices where entries[index].date < last {
                var rows = entries
                rows.remove(at: index)
                let less = book(rows)
                let note = "\(changes[0].state) \(log) without \(index)"
                XCTAssertEqual(less.summary, full.summary, note)
                XCTAssertEqual(less.days.reduce(0) { $0 + $1.gain }, full.days.reduce(0) { $0 + $1.gain }, note)
            }
        }
    }

    func testDeletingAPartialExpenseBeforeTheCapitalKeepsTheFirstDeposit() {
        let changes = [typed(1, 80), typed(1, 50, hour: 15, before: 50)]
        for entries in [[flow(1, -80, hour: 8), flow(1, 50, hour: 12)], [flow(1, 50, hour: 12)]] {
            let book = AssetPerformance(changes: changes, postings: entries, opening: flow(1, 80, hour: 9),
                                        openingBalance: 0, range: .all, today: date(1, hour: 20))
            XCTAssertEqual(book.summary.capital, 50)
            XCTAssertEqual(book.summary.profit, 0)
        }
    }

    func testDeletingTheFirstDepositOfAnEmptyCardKeepsItsCapital() {
        let changes = [typed(1, 0), typed(1, 50, hour: 15, before: 50)]
        for entries in [[flow(1, 50, hour: 12)], []] {
            let book = AssetPerformance(changes: changes, postings: entries, opening: flow(1, 80, hour: 9),
                                        openingBalance: 0, range: .all, today: date(1, hour: 20))
            XCTAssertEqual(book.summary.capital, 50)
            XCTAssertEqual(book.summary.profit, 0)
        }
    }

    func testFirstPurchaseKeepsTheMoneyAlreadyOnTheCard() {
        let row = coins(2, 1, moved: 50, before: 20)
        let book = AssetPerformance(changes: [row], postings: [flow(1, 20)], opening: flow(2, 50),
                                    prices: ["a": [CoinDay(day: date(2), vnd: 70)]], live: live(2, 70),
                                    range: .all, today: date(2))
        XCTAssertEqual(book.points.map(\.value), [20, 70])
        XCTAssertEqual(book.days.map(\.gain), [0, 0])
        XCTAssertEqual(book.summary.capital, 50)
    }

    func testSwapWithCashBackSellsOnlyTheCashPart() throws {
        let old = [Holding.coin(id: "a", quantity: 1)], new = [Holding.coin(id: "b", quantity: 1)]
        let prices = ["a": CoinPrice(vnd: 100, date: date(1)), "b": CoinPrice(vnd: 80, date: date(1))]
        let sale = try XCTUnwrap(AssetChange.Sale(from: old, to: new, prices: prices))
        XCTAssertNil(AssetChange.Sale(from: old, to: new, prices: ["a": CoinPrice(vnd: 100, date: date(1))]))
        let changes = [AssetChange(date: date(1), state: .holdings(old)),
                       AssetChange(date: date(1, hour: 9), state: .holdings(new), moved: -20, before: 100, sale: sale)]
        let book = AssetPerformance(changes: changes, opening: flow(1, 100), live: prices, range: .all, today: date(1, hour: 10))
        XCTAssertEqual(book.summary.capital, 80)
        XCTAssertEqual(book.summary.realised, 0)
        XCTAssertEqual(book.summary.profit, 0)
        XCTAssertEqual(book.days.map(\.gain), [0])
        let dearer = AssetChange.Sale(from: old, to: new, prices: prices.merging(
            ["b": CoinPrice(vnd: 150, date: date(1))]) { $1 })
        XCTAssertEqual(dearer?.isValid, true)
    }

    func testSellingAnUnpricedCoinTheSameDayReportsNoGain() {
        let changes = [coins(1, 1), typed(1, 0, hour: 9, moved: -90)]
        let book = AssetPerformance(changes: changes, range: .all, today: date(1, hour: 10))
        XCTAssertEqual(book.days.map(\.gain), [0])
    }

    func testTenYearsReplayQuickly() {
        let days = 3_650
        let changes = (1...days).map { typed($0, Int64($0) * 10, hour: 20) }
        let entries = (0..<5_000).map { flow($0 % days + 1, 5, hour: 9) }
        let clock = Date()
        let book = AssetPerformance(changes: changes, postings: entries, opening: flow(1, 10), range: .month, today: date(days))
        XCTAssertLessThan(Date().timeIntervalSince(clock), 2)
        XCTAssertLessThanOrEqual(book.points.count, 120)
    }

    func testOpeningResetsOnlyCostAndTypedMovementsAreIndependent() {
        let changes = [typed(1, 100), typed(2, 120, hour: 8, moved: 20, before: 100),
                       typed(2, 80, hour: 10, moved: -40, before: 120), typed(3, 91, before: 90)]
        let entries = [flow(3, 10)]
        let book = AssetPerformance(changes: changes, postings: entries, opening: flow(2, 90, hour: 9),
                                    range: .all, today: date(3))
        let removed = AssetPerformance(changes: changes, postings: entries, range: .all, today: date(3))
        XCTAssertEqual(book.days, removed.days)
        XCTAssertEqual(book.days.map(\.gain), [1, 0, 0])
        XCTAssertEqual(book.points.map(\.capital), [nil, 60, 70])
        XCTAssertEqual(book.summary.realised, 10)
        XCTAssertEqual(book.summary.profit, 21)
        XCTAssertEqual(book.summary.roi, 30)
        XCTAssertNil(removed.summary.capital)
        let deposit = AssetPerformance(changes: Array(changes.prefix(2)), opening: flow(1, 100),
                                       range: .all, today: date(2, hour: 12))
        XCTAssertEqual(deposit.summary.capital, 120)
        XCTAssertEqual(deposit.summary.roi, 0)
        XCTAssertEqual(deposit.days.first?.gain, 0)
    }

    func testSaleUsesQuantityEvenWithoutAPriceAndPersistsTheRatio() throws {
        let two = coins(1, 2), one = coins(2, 1)
        for prices: [String: CoinPrice] in [live(2, 100), live(2, 40), [:]] {
            let sale = try XCTUnwrap(AssetChange.Sale(from: two.state.holdings, to: one.state.holdings, prices: prices))
            let saved = try JSONDecoder().decode(AssetChange.Sale.self, from: JSONEncoder().encode(sale))
            let changes = [two, coins(2, 1, moved: -90, before: 80, sale: saved)]
            let book = AssetPerformance(changes: changes, opening: flow(1, 200), live: live(2, 100),
                                        range: .all, today: date(2))
            XCTAssertEqual(book.summary.capital, 100)
            XCTAssertEqual(book.summary.realised, -10)
            XCTAssertEqual(book.summary.profit, 0)
            XCTAssertEqual(book.summary.roi, 0)
            XCTAssertEqual(book.days.first?.gain, -10)
        }
        let all = try XCTUnwrap(AssetChange.Sale(from: one.state.holdings, to: [], prices: [:]))
        let sale = AssetChange(date: date(3), state: .typed(0), moved: -90, before: 120, sale: all)
        let closed = AssetPerformance(changes: [one, sale], opening: flow(2, 100),
                                      prices: ["a": [CoinDay(day: date(2), vnd: 120)]], range: .all, today: date(3))
        XCTAssertEqual(closed.summary.value, 0)
        XCTAssertEqual(closed.summary.capital, 0)
        XCTAssertEqual(closed.summary.realised, -10)
        XCTAssertNil(closed.summary.roi)
    }

    func testMultipleCoinsUseUnroundedCommonPricesOrRejectSale() throws {
        let pair: [Holding] = [.coin(id: "a", quantity: 2), .coin(id: "b", quantity: 1)]
        let next: [Holding] = [.coin(id: "a", quantity: 1), pair[1]]
        XCTAssertNil(AssetChange.Sale(from: pair, to: next, prices: live(2, 40)))
        var prices = live(2, 40)
        prices["b"] = CoinPrice(vnd: 120, date: date(2))
        let sale = try XCTUnwrap(AssetChange.Sale(from: pair, to: next, prices: prices))
        let changes = [AssetChange(date: date(1), state: .holdings(pair)),
                       AssetChange(date: date(2), state: .holdings(next), moved: -90, sale: sale)]
        let book = AssetPerformance(changes: changes, opening: flow(1, 200), live: prices, range: .all, today: date(2))
        XCTAssertEqual(book.summary.capital, 160)
        XCTAssertEqual(book.summary.realised, 50)
    }

    func testPaymentSurvivesRemovedOpeningAndTypedConversionOvernight() {
        let changes = [typed(1, 100), coins(2, 1, moved: 50, before: 100)]
        let book = AssetPerformance(changes: changes, opening: flow(2, 50), live: live(2, 150),
                                    range: .all, today: date(2))
        let removed = AssetPerformance(changes: changes, live: live(2, 150), range: .all, today: date(2))
        XCTAssertEqual(book.days, removed.days)
        XCTAssertEqual(book.days.map(\.gain), [0, 0])
        XCTAssertEqual(book.summary.capital, 50)
        XCTAssertNil(removed.summary.capital)
        for delta: Int64 in [-20, 20] {
            let value = 100 + delta
            let states = [typed(1, 100), coins(1, 1, hour: 12, before: value), typed(3, value)]
            let prices = ["a": [CoinDay(day: date(1), vnd: Decimal(value)), CoinDay(day: date(2), vnd: Decimal(value))]]
            let history = AssetPerformance(changes: states, postings: [flow(1, delta, hour: 10)],
                                           opening: flow(1, delta < 0 ? 80 : 100, hour: 9),
                                           prices: prices, range: .all, today: date(3))
            XCTAssertEqual(history.points.map(\.value), [value, value, value])
            XCTAssertEqual(history.days.map(\.gain), [0, 0, 0])
            XCTAssertEqual(history.summary.capital, delta < 0 ? 64 : 120)
            XCTAssertEqual(history.summary.profit, delta < 0 ? 16 : 0)
        }
    }

    func testFirstHoldingsBackfillOnlyUntilNextChange() {
        let prices = ["a": (1...10).map { CoinDay(day: date($0), vnd: 100) }]
        let book = AssetPerformance(changes: [coins(11, 1), coins(11, 2, hour: 1, moved: 100)],
                                    opening: flow(1, 100), prices: prices, live: live(11, 100),
                                    range: .all, today: date(11, hour: 8))
        XCTAssertEqual(book.points.map(\.value), Array(repeating: 100, count: 10) + [200])
        XCTAssertTrue(book.days.allSatisfy { $0.gain == 0 })
        XCTAssertEqual(book.summary.capital, 200)
        let paid = AssetPerformance(changes: [coins(11, 1, moved: 100), coins(11, 2, hour: 1, moved: 100)],
                                    opening: flow(1, 100), prices: prices, live: live(11, 100),
                                    range: .all, today: date(11, hour: 8))
        XCTAssertEqual(paid.days, book.days)
        XCTAssertEqual(paid.summary.capital, 200)
    }

    func testFirstPurchaseAndLaterFiftyCountOnceAndRoundHalfUp() {
        let changes = [coins(1, 2), coins(2, 3, moved: 50)]
        let book = AssetPerformance(changes: changes, opening: flow(1, 100), live: live(2, 50),
                                    range: .all, today: date(2))
        XCTAssertEqual(book.summary.capital, 150)
        XCTAssertEqual(book.summary.profit, 0)
        let small = AssetPerformance(changes: [typed(1, 4), typed(2, 2, moved: -2, before: 4)],
                                     opening: flow(1, 5), range: .all, today: date(2))
        XCTAssertEqual(small.summary.capital, 2)
        XCTAssertEqual(small.summary.realised, -1)
    }

    func testMissingQuoteCarriesMovementsAndDoesNotInventLiveProfit() {
        let changes = [coins(1, 1), coins(2, Decimal(12) / 10, moved: 20, before: 140)]
        let prices = ["a": [CoinDay(day: date(1), vnd: 100)]]
        let book = AssetPerformance(changes: changes, opening: flow(1, 100), prices: prices, live: live(3, 100),
                                    range: .all, today: date(3, hour: 8))
        XCTAssertEqual(book.points.map(\.value), [100, 120, 120])
        XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
        XCTAssertEqual(book.days[1].percent, 0)
        XCTAssertEqual(book.missingCoins, ["a"])
        let missing = AssetPerformance(changes: changes, opening: flow(1, 100), prices: prices, range: .all, today: date(2))
        XCTAssertNil(missing.summary.value)
        XCTAssertNil(missing.summary.profit)
        XCTAssertNil(missing.summary.roi)
        XCTAssertEqual(missing.summary.capital, 120)
    }

    func testOnlyRepairableClosesIncludingFormerCoinsAndSevenAMBoundary() {
        let prices = ["a": (36...400).map { CoinDay(day: date($0), vnd: 100) }]
        let book = AssetPerformance(changes: [coins(401, 1)], opening: flow(1, 100), prices: prices,
                                    live: live(401, 100), range: .all, today: date(401, hour: 8))
        XCTAssertEqual(book.points.first?.day, date(36))
        XCTAssertTrue(book.missingCoins.isEmpty)
        XCTAssertTrue(book.days.allSatisfy { $0.gain == 0 })
        let states = [coins(1, 1), typed(2, 100)]
        let early = date(2, hour: 6).addingTimeInterval(1800)
        XCTAssertEqual(CoinHistory.nextClose(after: early), date(2, hour: 7))
        XCTAssertEqual(CoinHistory.nextClose(after: date(2, hour: 7)), date(3, hour: 7))
        XCTAssertTrue(AssetPerformance(changes: states, range: .all, today: early).missingCoins.isEmpty)
        XCTAssertEqual(AssetPerformance(changes: states, range: .all, today: date(2, hour: 8)).missingCoins, ["a"])
        let repaired = AssetPerformance(changes: states, prices: ["a": [CoinDay(day: date(1), vnd: 100)]],
                                        range: .all, today: date(2, hour: 8))
        XCTAssertTrue(repaired.missingCoins.isEmpty)
        XCTAssertEqual(repaired.points.map(\.value), [100, 100])
    }

    func testSameDaySaleAndReentryKeepsBothPaymentsWithoutOpening() throws {
        let one = coins(1, 1)
        let sale = try XCTUnwrap(AssetChange.Sale(from: one.state.holdings, to: [], prices: [:]))
        let sold = AssetChange(date: date(1, hour: 1), state: .typed(0), moved: -90, before: 100, sale: sale)
        XCTAssertFalse(AssetChange.hasHeldCoins([typed(1, 100)]))
        XCTAssertTrue(AssetChange.hasHeldCoins([one, sold]))
        let changes = [one, sold, coins(1, 1, hour: 2, moved: 100, before: 0)]
        let book = AssetPerformance(changes: changes, live: live(1, 100), range: .all, today: date(1, hour: 3))
        XCTAssertNil(book.summary.capital)
        XCTAssertEqual(book.days.first?.gain, -10)
    }

    func testDeletingFundingDoesNotTurnClampedExpensesIntoGains() {
        let book = AssetPerformance(changes: [typed(1, 0)], postings: [flow(2, -20), flow(3, 30)],
                                    range: .all, today: date(3))
        XCTAssertEqual(book.points.map(\.value), [0, 0, 10])
        XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
    }

    func testBankCarriesAccountsAndReplaysOnlyLaterPostings() {
        let rows = [BalanceReading(account: "A", balance: 100, date: date(1)),
                    BalanceReading(account: "A", balance: 110, date: date(2, hour: 10))]
        let covered = WalletBalance.postingDate(date(2, hour: 10).addingTimeInterval(300), coveredAt: date(2, hour: 10))
        let postings = [MoneyFlow(date: covered, amount: 10), flow(2, -20, hour: 12)]
        let book = AssetPerformance(changes: [], postings: postings, bank: rows, range: .all, today: date(3))
        XCTAssertEqual(book.points.map(\.value), [100, 90, 90])
        XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
        let both = rows + [BalanceReading(account: "B", balance: 200, date: date(1))]
        let carried = AssetPerformance(changes: [], bank: both, range: .all, today: date(2, hour: 12))
        XCTAssertEqual(carried.points.map(\.value), [300, 310])
    }

    func testVietnameseMidnightTiesAndMovingBetweenCards() {
        let expense = MoneyFlow(date: date(2).addingTimeInterval(-60), amount: -20)
        let book = AssetPerformance(changes: [typed(1, 100)], postings: [expense, flow(2, 10)],
                                    range: .all, today: date(2))
        XCTAssertEqual(book.points.map(\.value), [80, 90])
        let tied = AssetPerformance(changes: [typed(1, 100), typed(2, 120)], postings: [flow(2, 20)],
                                    range: .all, today: date(2))
        XCTAssertEqual(tied.summary.value, 120)
        XCTAssertTrue(tied.days.allSatisfy { $0.gain == 0 })
        for entries: [MoneyFlow] in [[], [expense]] {
            let card = AssetPerformance(changes: [typed(1, 100)], postings: entries, range: .all, today: date(2))
            XCTAssertEqual(card.summary.value, entries.isEmpty ? 100 : 80)
            XCTAssertTrue(card.days.allSatisfy { $0.gain == 0 })
        }
    }

    func testGoldWithoutBookAndRangeBoundary() {
        let changes = [AssetChange(date: date(1), state: .holdings([.gold(chi: 1)]))]
        let prices: [GoldKind: [GoldDay]] = [.sjc: [GoldDay(day: date(1), buy: 100_000_000, sell: 100_000_000)],
                                            .ring: [GoldDay(day: date(2), buy: 120_000_000, sell: 120_000_000)]]
        let book = AssetPerformance(changes: changes, gold: prices, range: .all, today: date(5))
        XCTAssertEqual(book.days.map(\.gain), [0, 2_000_000, 0, 0, 0])
        let month = AssetPerformance(changes: [typed(1, 80), typed(5, 96)], range: .month, today: date(36))
        XCTAssertEqual(month.points.first?.day, date(5))
        XCTAssertEqual(month.days.last?.gain, 16)
        XCTAssertEqual(month.days.last?.percent, 20)
    }

    func testRandomWalletConservationAndDeletionAcrossRevaluations() {
        var seed: UInt64 = 173
        func random(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            return Int((seed >> 32) % UInt64(limit))
        }
        for _ in 0..<50 {
            var changes = [typed(1, 100_000)]
            var entries = [MoneyFlow]()
            var balance: Int64 = 100_000
            var reading = balance
            var anchor = date(1)
            var net: Int64 = 0
            for day in 2...35 {
                let amount = Int64(random(201) - 100)
                entries.append(flow(day, amount, hour: 9))
                balance += amount
                net += amount
                if random(4) == 0 {
                    let difference = Int64(random(201) - 100)
                    let moved = random(2) == 0 ? difference : 0
                    reading = balance + difference
                    anchor = date(day, hour: 10)
                    changes.append(typed(day, reading, hour: 10, moved: moved, before: balance))
                    balance = reading
                    net += moved
                }
            }
            func replay() -> AssetPerformance {
                let wallet = WalletBalance(typed: reading, updatedAt: anchor, entries: entries.map { ($0.date, $0.amount) })
                let book = AssetPerformance(changes: changes, postings: entries, range: .all, today: date(36))
                XCTAssertEqual(book.summary.value, wallet.amount)
                XCTAssertEqual(book.days.reduce(Int64(0)) { $0 + $1.gain + $1.moved }, wallet.amount - 100_000)
                return book
            }
            let book = replay()
            XCTAssertEqual(book.days.reduce(net) { $0 + $1.gain }, balance - 100_000)
            entries.remove(at: random(entries.count))
            XCTAssertEqual(replay().days.map(\.gain), book.days.map(\.gain))
        }
    }

    func testTenYearsWithFiveThousandLinkedPostings() {
        let entries = (1...5000).map { flow(1 + $0 % 3650, 1, hour: 9) }
        let changes = (1...3651).map { typed($0, 10_000 + Int64($0)) }
        let book = AssetPerformance(changes: changes, postings: entries, opening: flow(1, 10_000),
                                    range: .all, today: date(3651))
        XCTAssertEqual(book.days.count, 3651)
        XCTAssertLessThanOrEqual(book.points.count, 120)
        XCTAssertEqual(book.summary.value, 13_651)
        XCTAssertEqual(book.summary.capital, 15_000)
        XCTAssertEqual(book.days.reduce(Int64(0)) { $0 + $1.gain }, 3650 - 5000)
    }

    private func trade(_ day: Int, _ chi: Decimal, _ price: Int64, sell: Bool = false,
                       kind: GoldKind = .sjc, order: Int = 0) -> GoldTrade {
        GoldTrade(id: "t\(day)-\(order)", isBuy: !sell, kind: kind, chi: chi, pricePerChi: price,
                  date: date(day), order: order, note: "")
    }

    func testGoldUsesLedgerCostsAndSwitchesToFresherQuoteAfterThreeDays() throws {
        let trades = [trade(2, 1, 150, sell: true), trade(1, 2, 100),
                      trade(2, 1, 160, order: 1), trade(1, 1, 80, kind: .ring, order: 1)]
        let first = GoldDay(day: date(1), buy: 1_000, sell: 1_500)
        let second = GoldDay(day: date(2), buy: 1_100, sell: 1_500)
        let ring = GoldDay(day: date(3), buy: 900, sell: 950)
        let book = try AssetPerformance.gold(trades: trades, prices: [.sjc: [second, first], .ring: [ring]],
                                             range: .all, today: date(5))
        let ledger = try GoldTrades.ledger(trades, prices: [.sjc: second, .ring: ring], now: date(5))
        XCTAssertEqual(book.points.map(\.capital), [280, 320, 320, 320, 320])
        XCTAssertEqual(book.points.map(\.value), [300, 330, 310, 310, 270])
        XCTAssertEqual(book.days.map(\.gain), [-40, -20, 20, 20])
        XCTAssertEqual(book.days[2].percent ?? 0, 2000.0 / 460, accuracy: 0.000001)
        XCTAssertEqual(book.summary.value, Portfolio.total(ledger.positions.compactMap(\.value)))
        XCTAssertEqual(book.summary.capital, Portfolio.total(ledger.positions.map(\.cost)))
        XCTAssertEqual(book.summary.profit, ledger.unrealised)
        XCTAssertEqual(book.summary.realised, ledger.realised)
        XCTAssertEqual(book.summary.realised, 30)
        XCTAssertEqual(book.summary.roi, -15.625)
    }

    func testGoldFallbackStaysOnEffectiveDayWhenReopened() throws {
        let prices: [GoldKind: [GoldDay]] = [
            .sjc: [GoldDay(day: date(1), buy: 1_000, sell: 1_100)],
            .ring: [GoldDay(day: date(2), buy: 1_200, sell: 1_300)]
        ]
        for end in [4, 5, 8] {
            let book = try AssetPerformance.gold(trades: [trade(1, 1, 100)], prices: prices,
                                                 range: .all, today: date(end))
            XCTAssertEqual(book.days.filter { $0.gain != 0 }.map(\.day), [date(4)])
            XCTAssertEqual(book.points[3].value, 120)
        }
    }

    func testGoldBoughtBeforeTheFirstPriceStartsThereWithoutADailyLoss() throws {
        let trades = [trade(1, 1, 100), trade(2, 1, 100), trade(6, 1, 50, kind: .ring)]
        let prices = [GoldDay(day: date(5), buy: 1_100, sell: 1_200), GoldDay(day: date(6), buy: 1_200, sell: 1_300)]
        let book = try AssetPerformance.gold(trades: Array(trades.prefix(2)), prices: [.sjc: prices],
                                             range: .all, today: date(6))
        XCTAssertEqual(book.points.map(\.day), [date(5), date(6)])
        XCTAssertEqual(book.points.map(\.value), [220, 240])
        XCTAssertEqual(book.points.map(\.capital), [200, 200])
        XCTAssertEqual(book.days.map(\.gain), [20, 0])
        XCTAssertNil(book.days[1].percent)
        XCTAssertEqual(book.summary.profit, 40)
        let none = try AssetPerformance.gold(trades: trades, prices: [:], range: .all, today: date(7))
        XCTAssertEqual(none.days.map(\.gain), [0])
        XCTAssertNil(none.summary.profit)
    }

    func testGoldFractionalCostFullSaleAndInvalidBook() throws {
        let quote = GoldDay(day: date(1), buy: 1_020, sell: 1_100)
        let buy = trade(1, Decimal(1) / 2, 101)
        let sale = trade(2, Decimal(1) / 2, 105, sell: true)
        let open = try AssetPerformance.gold(trades: [buy], prices: [.sjc: [quote]], range: .all, today: date(1))
        XCTAssertEqual(open.summary.value, 51)
        XCTAssertEqual(open.summary.capital, 51)
        XCTAssertEqual(open.summary.profit, 1)
        let closed = try AssetPerformance.gold(trades: [sale, buy], prices: [.sjc: [quote]], range: .all, today: date(3))
        XCTAssertEqual(closed.points.map(\.capital), [51, 0, 0])
        XCTAssertEqual(closed.summary.value, 0)
        XCTAssertEqual(closed.summary.realised, 2)
        XCTAssertNil(closed.summary.roi)
        XCTAssertThrowsError(try AssetPerformance.gold(trades: [sale], prices: [:], range: .all, today: date(3)))
    }

    func testTenYearGoldHistoryKeepsTradeDatesAndAllDailyRows() throws {
        let trades = (0..<200).map { trade(1 + $0 * 18, 1, 100) }
        let prices = (1...3650).map { GoldDay(day: date($0), buy: 1_100, sell: 1_200) }
        let book = try AssetPerformance.gold(trades: trades, prices: [.sjc: prices], range: .all, today: date(3650))
        XCTAssertEqual(book.days.count, 3650)
        XCTAssertEqual(book.points.count, 120)
        let tradeDays = Set(trades.map(\.date))
        XCTAssertTrue(book.points.dropLast().allSatisfy { tradeDays.contains($0.day) })
        XCTAssertTrue(book.points.contains { $0.day > date(2700) && $0.day < date(3200) })
        XCTAssertEqual(book.summary.value, 22_000)
        XCTAssertEqual(book.summary.capital, 20_000)
        XCTAssertEqual(book.summary.profit, 2_000)
    }
}
