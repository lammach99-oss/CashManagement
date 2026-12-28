import CashCore
import Foundation
import XCTest

final class AssetPerformanceTests: XCTestCase {
    private let calendar = Prices.calendar

    private let first = Prices.calendar.date(from: DateComponents(year: 2024, month: 1, day: 1))!

    private func date(_ day: Int, hour: Int = 0) -> Date {
        first.addingTimeInterval(TimeInterval((day - 1) * 86_400 + hour * 3_600))
    }

    private func flow(_ day: Int, _ amount: Int64, before: Int64? = nil, hour: Int = 0) -> MoneyFlow {
        MoneyFlow(date: date(day, hour: hour), amount: amount, before: before)
    }

    func testReplayRecomputesClosesAndWithdrawalBasisFromSurvivingPostings() {
        let first = date(1, hour: 9)
        let opening = MoneyFlow(date: first, amount: 80, isOpening: true)
        func replay(_ postings: [MoneyFlow], revalued: Bool) -> AssetPerformance {
            let second = revalued ? date(2, hour: 9) : first
            let rows = AssetPerformance.replay(readings: [
                (date(1), 100, first), (date(2), revalued ? 200 : 100, second),
                (date(3), revalued ? 150 : 100, revalued ? date(3) : first)
            ], postings: postings, calendar: calendar)
            return AssetPerformance(values: rows.values, flows: [opening] + rows.flows, tracksCapital: false,
                                    range: .all, today: date(3), calendar: calendar)
        }
        for amount: Int64 in [20, 10, 0] {
            let entries = amount == 0 ? [] : [flow(2, -amount, hour: 12)]
            let result = replay(entries, revalued: false)
            XCTAssertEqual(result.points.map(\.value), [100, 100 - amount, 100 - amount])
            XCTAssertEqual(result.days.map(\.gain), [0, 0, 0])
            XCTAssertEqual(result.summary.capital, 80 - amount * 4 / 5)
        }
        let changed = replay([flow(2, -50, hour: 12)], revalued: true)
        XCTAssertEqual(changed.summary.capital, 60)
        XCTAssertEqual(changed.summary.profit, 90)
        let earlier = replay([flow(2, -50, hour: 8)], revalued: true)
        XCTAssertEqual(earlier.summary.capital, 40)
        XCTAssertEqual(earlier.points[1].value, 200)
    }

    func testOpeningStartsCapitalBetweenMovementsWithoutChangingDailyGain() {
        let moves = [flow(1, 80), flow(2, 20, hour: 8),
                     MoneyFlow(date: date(2, hour: 9), amount: 90, isOpening: true),
                     flow(2, -40, before: 120, hour: 10), flow(3, 10)]
        let book = AssetPerformance(values: [(date(1), 100), (date(2), 80), (date(3), 91)],
                                    flows: moves, tracksCapital: false, range: .all, today: date(3), calendar: calendar)
        XCTAssertEqual(book.points.map(\.capital), [nil, 60, 70])
        XCTAssertEqual(book.days.map(\.gain), [1, 0, 20])
        XCTAssertEqual(book.days[1].percent, 0)
        XCTAssertEqual(book.summary.realised, 10)
        XCTAssertEqual(book.summary.profit, 21)
        XCTAssertEqual(book.summary.roi, 30)
    }

    func testFirstWithdrawalUsesKnownBalanceEvenBeforeTrackingStarts() {
        let opening = MoneyFlow(date: date(1, hour: 1), amount: 90, isOpening: true)
        for flows in [[opening, flow(1, -40, before: 120, hour: 2)], [flow(1, -40, before: 120)]] {
            let book = AssetPerformance(values: [(date(1), 85)], flows: flows, tracksCapital: false,
                                        range: .all, today: date(1), calendar: calendar)
            XCTAssertEqual(book.days.first?.gain, 5)
            XCTAssertEqual(book.days.first?.percent ?? 0, 500.0 / 120, accuracy: 0.000001)
        }
    }

    func testOpeningClearsRealisedAndDoesNotMoveAnUnquotedBalance() {
        let moves = [flow(1, 100), flow(2, -60, before: 120),
                     MoneyFlow(date: date(3), amount: 45, isOpening: true)]
        let book = AssetPerformance(values: [], flows: moves, tracksCapital: true,
                                    range: .all, today: date(3), calendar: calendar)
        XCTAssertEqual(book.points.map(\.capital), [100, 50, 45])
        XCTAssertEqual(book.points.map(\.value), [100, 60, 60])
        XCTAssertEqual(book.summary.realised, 0)
        XCTAssertEqual(book.days.first?.gain, 0)
    }

    func testBuyAddWithdrawCloseAndReenter() {
        let moves = [flow(5, 80), flow(3, -60, before: 240), flow(1, 100),
                     flow(4, -150, before: 150), flow(2, 60)]
        let book = AssetPerformance(values: [(date(4), 0), (date(2), 200), (date(1), 100),
                                             (date(3), 180), (date(5), 100)],
                                    flows: moves, tracksCapital: true, range: .all, today: date(5), calendar: calendar)
        XCTAssertEqual(book.points.map(\.capital), [100, 160, 120, 0, 80])
        XCTAssertEqual(book.days.map(\.gain), [20, -30, 40, 40, 0])
        XCTAssertEqual(book.days.map(\.day), [date(5), date(4), date(3), date(2), date(1)])
        XCTAssertEqual(book.days[1].percent ?? 0, -100.0 / 6, accuracy: 0.000001)
        XCTAssertEqual(book.days[2].percent, 20)
        XCTAssertEqual(book.days[3].percent, 25)
        XCTAssertEqual(book.summary.value, 100)
        XCTAssertEqual(book.summary.capital, 80)
        XCTAssertEqual(book.summary.profit, 20)
        XCTAssertEqual(book.summary.roi, 25)
        XCTAssertEqual(book.summary.realised, 50)
    }

    func testFlowBeforeFirstReadingAndSeveralMovesOnMissingDay() {
        let moves = [flow(3, -50, hour: 20), flow(1, 100), flow(3, 80, hour: 8)]
        let book = AssetPerformance(values: [(date(2, hour: 23), 120), (date(5), 165)],
                                    flows: moves, tracksCapital: true, range: .all, today: date(6), calendar: calendar)
        XCTAssertEqual(book.points.map(\.value), [100, 120, 150, 150, 165, 165])
        XCTAssertEqual(book.points.map(\.capital), [100, 100, 135, 135, 135, 135])
        XCTAssertEqual(book.days.map(\.day), [date(6), date(5), date(3), date(2), date(1)])
        XCTAssertEqual(book.days.map(\.gain), [0, 15, 0, 20, 0])
        XCTAssertEqual(book.days.map(\.percent), [0, 10, 0, 20, 0])
        XCTAssertEqual(book.summary.realised, 5)
    }

    func testSameDayGrossDepositsAndRoundedCostOfLoss() {
        // The sale removes 2.5 rounded to 3. The last sale takes the remaining 2.
        let moves = [flow(1, 5), flow(1, -2, before: 4)]
        let first = AssetPerformance(values: [(date(1), 2)], flows: moves, tracksCapital: true,
                                     range: .all, today: date(1), calendar: calendar)
        XCTAssertEqual(first.days.count, 1)
        XCTAssertEqual(first.days.first?.gain, -1)
        XCTAssertEqual(first.days.first?.percent, -20)
        XCTAssertEqual(first.summary.capital, 2)
        XCTAssertEqual(first.summary.realised, -1)
        let closed = AssetPerformance(values: [(date(1), 2), (date(2), 0)], flows: moves + [flow(2, -1, before: 1)],
                                      tracksCapital: true, range: .all, today: date(2), calendar: calendar)
        XCTAssertEqual(closed.summary.capital, 0)
        XCTAssertEqual(closed.summary.realised, -2)
        XCTAssertNil(closed.summary.roi)
    }

    func testUntrackedOpeningValueZeroAndVietnameseMidnight() {
        let midnight = date(2)
        let book = AssetPerformance(values: [(midnight, 0), (midnight.addingTimeInterval(-1), 75),
                                             (date(3), 10), (date(1), 50)],
                                    flows: [], tracksCapital: false, range: .all, today: date(3), calendar: calendar)
        XCTAssertEqual(book.points.map(\.value), [75, 0, 10])
        XCTAssertTrue(book.points.allSatisfy { $0.capital == nil })
        XCTAssertEqual(book.days.map(\.gain), [10, -75, 0])
        XCTAssertEqual(book.days.map(\.percent), [nil, -100, nil])
        XCTAssertNil(book.summary.capital)
        XCTAssertNil(book.summary.profit)
        XCTAssertNil(book.summary.roi)
        XCTAssertNil(book.summary.realised)
    }

    func testLimitsKeepTheFullIntermediateAmountAndClampOnlyTheResult() {
        let book = AssetPerformance(values: [(date(1), .max), (date(2), 0)],
                                    flows: [flow(1, .max), flow(1, .max), flow(2, .min, before: .max)],
                                    tracksCapital: true, range: .all, today: date(2), calendar: calendar)
        XCTAssertEqual(book.points.map(\.capital), [Int64.max, 0])
        XCTAssertEqual(book.days.map(\.gain), [1, -Int64.max])
        XCTAssertEqual(book.summary.realised, Int64.min + 2)
        let deposits = [flow(1, .max), flow(1, .max), flow(1, .max)]
        let partial = AssetPerformance(values: [(date(2), 1)], flows: deposits + [flow(2, 1 - Int64.max, before: .max)],
                                       tracksCapital: true, range: .all, today: date(2), calendar: calendar)
        XCTAssertEqual(partial.summary.capital, 3)
        XCTAssertEqual(partial.summary.profit, -2)
        XCTAssertEqual(partial.summary.realised, Int64.min)
        let open = AssetPerformance(values: [(date(1), .max)], flows: deposits, tracksCapital: true,
                                    range: .all, today: date(1), calendar: calendar)
        XCTAssertEqual(open.summary.roi ?? 0, -200.0 / 3, accuracy: 0.000001)
        let large = AssetPerformance(values: [(date(1), .min), (date(2), .max)],
                                     flows: [], tracksCapital: false, range: .all, today: date(2), calendar: calendar)
        XCTAssertEqual(large.days.first?.gain, Int64.max)
        XCTAssertNil(large.days.first?.percent)
    }

    func testRangeStartsWithCarryAndUsesPreviousCloseEvenAtTheEdge() {
        let end = calendar.date(from: DateComponents(year: 2024, month: 2, day: 5))!
        let moves = [flow(1, 100), flow(4, -20, before: 100), flow(6, 10), flow(50, 500)]
        func book(_ range: NetWorthSeries.Range, reading: Int) -> AssetPerformance {
            AssetPerformance(values: [(date(1), 100), (date(4), 80), (date(reading), 96), (date(50), 777)],
                             flows: moves, tracksCapital: true, range: range, today: end, calendar: calendar)
        }
        let month = book(.month, reading: 7)
        XCTAssertEqual(month.summary, book(.all, reading: 7).summary)
        XCTAssertEqual(month.summary.capital, 90)
        XCTAssertEqual(month.summary.profit, 6)
        XCTAssertEqual(month.points.first?.day, date(5))
        XCTAssertEqual(month.points.first?.value, 80)
        XCTAssertEqual(month.points.first?.capital, 80)
        XCTAssertEqual(month.days.map(\.day), [end, date(7), date(6)])
        let edge = book(.month, reading: 5)
        XCTAssertEqual(edge.points.first?.value, 96)
        XCTAssertEqual(edge.days.last?.gain, 16)
        XCTAssertEqual(edge.days.last?.percent, 20)
    }

    func testLongChartPrioritisesExtremesAndCapitalWithoutSamplingTheList() {
        let values = (1...365).map { i -> (Date, Int64) in
            (date(i), i == 131 ? 0 : i == 132 ? 400 : 100)
        }
        for count in [5, 119, 120, 200] {
            let moves = (1...count).map { flow($0, 1) }
            let book = AssetPerformance(values: values, flows: moves, tracksCapital: true,
                                        range: .all, today: date(365), calendar: calendar)
            let dates = book.points.map(\.day)
            XCTAssertEqual(dates, Set(dates).sorted())
            XCTAssertLessThanOrEqual(dates.count, 120)
            XCTAssertEqual(dates.first, date(1))
            XCTAssertEqual(dates.last, date(365))
            XCTAssertTrue(dates.contains(date(131)))
            XCTAssertTrue(dates.contains(date(132)))
            if count == 5 { XCTAssertEqual(Array(dates.prefix(5)), (1...5).map { date($0) }) }
            XCTAssertEqual(book.days.count, 365)
        }
        let short = AssetPerformance(values: [], flows: (1...95).map { flow($0, 1) }, tracksCapital: true,
                                     range: .all, today: date(120), calendar: calendar)
        XCTAssertEqual(short.points.count, 120)
    }

    func testCoinQuantitiesBackfillToFirstFlowAndMissingQuotesHoldTheWholeWallet() {
        let first: [Holding] = [.coin(id: "small", quantity: 1_000_000_000), .coin(id: "other", quantity: 2)]
        let next: [Holding] = [.coin(id: "small", quantity: 2_000_000_000), .coin(id: "other", quantity: 1)]
        let small = Decimal(125) / 10_000_000_000
        let prices = [
            "small": [CoinDay(day: date(1), vnd: 1), CoinDay(day: date(4), vnd: 1),
                      CoinDay(day: date(2), vnd: small), CoinDay(day: date(5), vnd: small)],
            "other": [CoinDay(day: date(1), vnd: 1), CoinDay(day: date(2), vnd: 10),
                      CoinDay(day: date(5), vnd: 20)]
        ]
        let live = ["small": CoinPrice(vnd: small * 2, date: date(6)),
                    "other": CoinPrice(vnd: 21, date: date(6))]
        let book = AssetPerformance.coins(quantities: [(date(5), next), (date(3), first)], prices: prices,
                                          live: live, flows: [flow(2, 30), flow(4, 5)], range: .all, today: date(6))
        XCTAssertEqual(book.points.first?.day, date(2))
        XCTAssertEqual(book.points.map(\.value), [32, 32, 37, 45, 71])
        XCTAssertEqual(book.days.map(\.day), [date(6), date(5), date(4), date(2)])
        XCTAssertEqual(book.days.map(\.gain), [26, 8, 0, 2])
        XCTAssertEqual(book.summary.profit, 36)
        XCTAssertEqual(book.summary.capital, 35)
    }

    func testIncompleteQuotesCarryNetEvenWhenExecutionPricesDiffer() {
        let holdings: [Holding] = [.coin(id: "a", quantity: 1)]
        let moves = [flow(1, 100), flow(2, 20, before: 140), flow(3, -10, before: 150)]
        let book = AssetPerformance.coins(quantities: [(date(1), holdings)], prices: [:],
                                          live: ["a": CoinPrice(vnd: 110, date: date(4))],
                                          flows: moves, range: .all, today: date(4))
        XCTAssertEqual(book.points.map(\.value), [100, 120, 110, 110])
        XCTAssertEqual(book.days.map(\.gain), [0, 0, 0, 0])
        XCTAssertEqual(book.summary.capital, 112)
    }

    func testTypedDaysLimitCoinBackfillAndKeepPostingsInCapital() {
        let holding = Holding.coin(id: "a", quantity: 1)
        let prices = ["a": [CoinDay(day: date(1), vnd: 900), CoinDay(day: date(2), vnd: 900)]]
        let opening = MoneyFlow(date: date(1, hour: 9), amount: 100, isOpening: true)
        let book = AssetPerformance.coins(quantities: [(date(3), [holding])], prices: prices,
                                          live: ["a": CoinPrice(vnd: 120, date: date(3))],
                                          flows: [opening, flow(2, 20)], tracksCapital: false,
                                          typed: [(date(1), 100), (date(2), 120)], range: .all, today: date(3))
        XCTAssertEqual(book.points.map(\.value), [100, 120, 120])
        XCTAssertEqual(book.summary.capital, 120)
        XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
    }

    func testFirstPaymentAfterTypedDaysStartsCapitalWithoutErasingPriorMovements() {
        let purchase = MoneyFlow(date: date(3, hour: 10), amount: 30, isOpening: true, isPurchase: true)
        let book = AssetPerformance.coins(quantities: [(date(3), [.coin(id: "a", quantity: 1)])], prices: [:],
                                          live: ["a": CoinPrice(vnd: 150, date: date(3))],
                                          flows: [flow(2, 20), purchase], tracksCapital: false,
                                          typed: [(date(1), 100), (date(2), 120)], range: .all, today: date(3))
        XCTAssertEqual(book.points.map(\.capital), [nil, nil, 30])
        XCTAssertEqual(book.days.map(\.gain), [0, 0, 0])
    }

    func testCoinMovementWithoutPurchaseKeepsEarlierDaysUntracked() {
        let holding = Holding.coin(id: "a", quantity: 1)
        let prices = ["a": [CoinDay(day: date(1), vnd: 10), CoinDay(day: date(2), vnd: 15)]]
        let book = AssetPerformance.coins(quantities: [(date(1), [holding])], prices: prices, live: [:],
                                          flows: [flow(2, 4)], tracksCapital: false, range: .all, today: date(3))
        XCTAssertEqual(book.points.map(\.value), [10, 15, 15])
        XCTAssertEqual(book.days.map(\.gain), [0, 1, 0])
        XCTAssertNil(book.summary.capital)
    }

    func testIncompleteLiveWalletAndEmptyQuantityReading() {
        let coins: [Holding] = [.coin(id: "a", quantity: 2), .coin(id: "b", quantity: 3)]
        let prices = ["a": [CoinDay(day: date(1), vnd: 1)], "b": [CoinDay(day: date(1), vnd: 2)]]
        let live = ["a": CoinPrice(vnd: 100, date: date(2))]
        let held = AssetPerformance.coins(quantities: [(date(1), coins)], prices: prices, live: live,
                                          flows: [], range: .all, today: date(2))
        XCTAssertEqual(held.summary.value, 8)
        XCTAssertNil(held.summary.capital)
        let sold = AssetPerformance.coins(quantities: [(date(1), coins), (date(2), [])], prices: prices, live: [:],
                                          flows: [flow(1, 7), flow(2, -8, before: 8)], range: .all, today: date(3))
        XCTAssertEqual(sold.points.map(\.value), [8, 0, 0])
        XCTAssertEqual(sold.summary.realised, 1)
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
