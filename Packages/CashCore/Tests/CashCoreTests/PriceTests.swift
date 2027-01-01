import CashCore
import Foundation
import XCTest

final class PriceTests: XCTestCase {
    private let today = Date(timeIntervalSince1970: 1_798_045_200) // 24 Dec 2026, 00:00 UTC+7

    func testRefreshDue() {
        func due(_ age: TimeInterval?, missing: Bool = false, failedAgo: TimeInterval? = nil,
                 limited: Bool = false, repeated: Bool = false, force: Bool = false) -> Bool {
            Prices.refreshDue(now: today, lastSuccess: age.map { today.addingTimeInterval(-$0) },
                              requested: ["bitcoin"], covered: ["bitcoin"], stored: missing ? [] : ["bitcoin"],
                              failure: failedAgo.map { (today.addingTimeInterval(-$0), limited, repeated) },
                              force: force)
        }

        XCTAssertTrue(due(nil))
        XCTAssertTrue(due(-1))
        XCTAssertFalse(due(0))
        XCTAssertFalse(due(599))
        XCTAssertTrue(due(600))
        XCTAssertTrue(due(10, missing: true))
        XCTAssertFalse(due(nil, missing: true, failedAgo: 59))
        XCTAssertTrue(due(nil, missing: true, failedAgo: 60))
        XCTAssertTrue(due(120, failedAgo: 60))
        XCTAssertFalse(due(10, missing: true, failedAgo: 1, limited: true))
        XCTAssertFalse(due(900, failedAgo: 299, limited: true))
        XCTAssertTrue(due(900, failedAgo: 300, limited: true))
        XCTAssertFalse(due(900, failedAgo: 299, repeated: true))
        XCTAssertTrue(due(900, failedAgo: 300, repeated: true))
        XCTAssertTrue(due(10, failedAgo: 1, repeated: true, force: true))
        XCTAssertTrue(due(-1, failedAgo: -1))
        XCTAssertTrue(due(10, force: true))
        XCTAssertTrue(due(10, missing: true, failedAgo: 1, limited: true, force: true))
    }

    func testRefreshNeedsBothCoverageAndStoredPrice() {
        func due(covered: Set<String>, stored: Set<String>) -> Bool {
            Prices.refreshDue(now: today, lastSuccess: today, requested: ["bitcoin", "ethereum"],
                              covered: covered, stored: stored, failure: nil, force: false)
        }
        let both: Set<String> = ["bitcoin", "ethereum"]
        XCTAssertTrue(due(covered: ["bitcoin"], stored: both))
        XCTAssertTrue(due(covered: both, stored: ["bitcoin"]))
        XCTAssertFalse(due(covered: both, stored: both))
    }

    func testDelayedReplyAndDeferredForce() {
        let ids: Set<String> = ["bitcoin", "ethereum"]
        func due(after elapsed: TimeInterval, force: Bool) -> Bool {
            Prices.refreshDue(now: today.addingTimeInterval(elapsed), lastSuccess: today,
                              requested: ids, covered: ids, stored: ids, failure: nil, force: force)
        }
        XCTAssertTrue(due(after: 601, force: false), "The request started before suspension")
        XCTAssertFalse(due(after: 60, force: false))
        XCTAssertTrue(due(after: 60, force: true), "A deferred force still runs on the next tick")
    }

    func testVietnameseQuantities() throws {
        XCTAssertEqual(Quantity.parse("0,125"), Decimal(string: "0.125"))
        XCTAssertNil(Quantity.parse("0.125"))
        XCTAssertNil(Quantity.parse("01.125"))
        XCTAssertEqual(Quantity.parse("0,02"), Decimal(string: "0.02"))
        XCTAssertEqual(Quantity.parse("1.000"), 1_000)
        XCTAssertEqual(Quantity.parse(" 1.000,5 "), Decimal(string: "1000.5"))
        XCTAssertEqual(Quantity.parse("1.200.003,00"), 1_200_003)
        let tiny = try XCTUnwrap(Quantity.parse("0,0000000000000000001"))
        XCTAssertEqual(Quantity.text(tiny), "0,0000000000000000001")
        XCTAssertEqual(Quantity.text(try XCTUnwrap(Quantity.parse("001,200"))), "1,2")
        for text in ["", "0", "-1", "+2", "1,2,3", "1,", ",2", "1.23", "1..234",
                     "1.2,3", "1,2.000", "3e2", "2 BTC", "1 2", String(repeating: "9", count: 90)] {
            XCTAssertNil(Quantity.parse(text), text)
        }
    }

    func testCoinDirectoryAndHoldingsRoundTrip() throws {
        XCTAssertEqual(Coins.all.prefix(7).map(\.symbol), ["BTC", "ETH", "USDT", "BNB", "SOL", "XRP", "USDC"])
        XCTAssertEqual(Coins.all.count, Set(Coins.all.map(\.id)).count)
        let holdings: [Holding] = [.gold(chi: 3), .coin(id: "bitcoin", quantity: try XCTUnwrap(Quantity.parse("0,02")))]
        let data = try JSONEncoder().encode(holdings)
        XCTAssertEqual(try JSONDecoder().decode([Holding].self, from: data), holdings)
    }

    func testGoldKeepsFirstValidQuotePerVietnameseDayInAscendingOrder() throws {
        let data = Data("""
        {"success":true,"days":30,"type":"SJL1L10","history":[
          {"date":"2026-12-24","prices":{"SJL1L10":{"name":"SJC 9999","buy":131500000,"sell":135500000,
            "day_change_buy":1000000,"day_change_sell":1000000,"updates":3}}},
          {"date":"2026-12-24","prices":{"SJL1L10":{"buy":100000000,"sell":110000000}}},
          {"date":"2026-12-23","prices":{"SJL1L10":{"buy":0,"sell":20000000}}},
          {"date":"2026-12-23","prices":{"SJL1L10":{"buy":10000000,"sell":1000000000}}},
          {"date":"2026-12-22","prices":{"SJL1L10":{"buy":30000000,"sell":20000000}}},
          {"date":"2026-12-21","prices":{"SJL1L10":{"buy":9999999,"sell":20000000}}},
          {"date":"2026-12-20","prices":{"SJL1L10":{"buy":130000000,"sell":1000000001}}},
          {"date":"2026-12-19","prices":{"SJL1L10":{"buy":130000000}}},
          {"date":"2026-12-18","prices":{"SJ9999":{"buy":130000000,"sell":135000000}}},
          {"date":"2026-02-30","prices":{"SJL1L10":{"buy":130000000,"sell":135000000}}},
          {"date":"2026-12-17","prices":{"SJL1L10":{"buy":"bad","sell":135000000}}},
          {},null
        ]}
        """.utf8)
        XCTAssertEqual(try Prices.goldDays(data, kind: .sjc), [
            GoldDay(day: today.addingTimeInterval(-86_400), buy: 10_000_000, sell: 1_000_000_000),
            GoldDay(day: today, buy: 131_500_000, sell: 135_500_000)
        ])
        let yesterday = try Prices.goldDays(data, kind: .sjc, through: today.addingTimeInterval(-1))
        XCTAssertEqual(yesterday.map(\.buy), [10_000_000])
        XCTAssertThrowsError(try Prices.goldDays(data, kind: .ring))
        XCTAssertThrowsError(try Prices.goldDays(Data("{}".utf8), kind: .sjc))
        let ring = """
        {"success":true,"type":"SJ9999","history":[
          {"date":"2026-12-24","prices":{"SJ9999":{"buy":120000000,"sell":120000000}}}
        ]}
        """
        XCTAssertEqual(try Prices.goldDays(Data(ring.utf8), kind: .ring).first?.buy, 120_000_000)
        let failed = ring.replacingOccurrences(of: "true", with: "false")
        XCTAssertThrowsError(try Prices.goldDays(Data(failed.utf8), kind: .ring))
    }

    func testCoinsDecodeDecimalAndSkipOnlyInvalidOrUnrequestedQuotes() throws {
        let data = Data("""
        {"bitcoin":{"vnd":1293469734,"last_updated_at":1798125398},
         "pepe":{"vnd":0.0000000000001234567890123456789,"last_updated_at":1798125390},
         "tether":{"vnd":0,"last_updated_at":1798125398},
         "solana":{"vnd":-1,"last_updated_at":1798125398},
         "ethereum":{"vnd":999},
         "ripple":{"last_updated_at":1798125398},
         "sui":{"vnd":"oops","last_updated_at":1798125398},
         "tron":{"vnd":1,"last_updated_at":0},
         "extra":{"vnd":1,"last_updated_at":1798125398}}
        """.utf8)
        let prices = try Prices.coinPrices(data, ids: Set(Coins.all.map(\.id)))
        XCTAssertEqual(prices.count, 2)
        let early = try Prices.coinPrices(data, ids: ["bitcoin", "pepe"],
                                          through: Date(timeIntervalSince1970: 1_798_125_391))
        XCTAssertEqual(Set(early.keys), Set(["pepe"]))
        XCTAssertEqual(prices["bitcoin"]?.vnd, 1_293_469_734)
        XCTAssertEqual(prices["bitcoin"]?.date, Date(timeIntervalSince1970: 1_798_125_398))
        XCTAssertEqual(prices["pepe"]?.vnd, Decimal(string: "0.0000000000001234567890123456789"))
    }

    func testGoldUsesBuyPerChiAndThreeVietnameseCalendarDays() {
        func day(_ age: Int, buy: Int64) -> GoldDay {
            GoldDay(day: today.addingTimeInterval(-86_400 * Double(age)), buy: buy, sell: 150_000_000)
        }
        let sjc = day(2, buy: 131_500_000)
        let ring = day(1, buy: 120_000_000)
        let holdings: [Holding] = [.gold(chi: 2)]
        let now = today.addingTimeInterval(86_399)
        let fresh = Prices.value(of: holdings, gold: [.sjc: sjc, .ring: ring], coins: [:], now: now)
        XCTAssertEqual(fresh.amount, 26_300_000)
        XCTAssertEqual(fresh.priceDate, sjc.day)
        XCTAssertEqual(fresh.goldKind, .sjc)
        let fallback = Prices.value(of: holdings, gold: [.sjc: sjc, .ring: ring], coins: [:],
                                    now: now.addingTimeInterval(1))
        XCTAssertEqual(fallback.amount, 24_000_000)
        XCTAssertEqual(fallback.priceDate, ring.day)
        XCTAssertEqual(fallback.goldKind, .ring)
        let older = day(4, buy: 110_000_000)
        let stale = Prices.value(of: holdings, gold: [.sjc: older, .ring: sjc], coins: [:],
                                 now: now.addingTimeInterval(10 * 86_400))
        XCTAssertEqual(stale.goldKind, .ring)
        let old = Prices.value(of: holdings, gold: [.sjc: sjc, .ring: older], coins: [:],
                               now: now.addingTimeInterval(10 * 86_400))
        XCTAssertEqual(old.goldKind, .sjc)
        XCTAssertEqual(Prices.value(of: holdings, gold: [.ring: older], coins: [:], now: now).goldKind, .ring)
        XCTAssertNil(Prices.value(of: holdings, gold: [:], coins: [:], now: now).amount)
    }

    func testSumBeforeRoundingAndUseOldestPriceDate() throws {
        let prices = [
            "bitcoin": CoinPrice(vnd: 1_293_469_734, date: today.addingTimeInterval(60)),
            "pepe": CoinPrice(vnd: try XCTUnwrap(Quantity.parse("0,0000000000004")), date: today)
        ]
        let holdings: [Holding] = [.coin(id: "bitcoin", quantity: try XCTUnwrap(Quantity.parse("0,02"))),
                                   .coin(id: "pepe", quantity: 1_000_000_000_000)]
        let value = Prices.value(of: holdings, gold: [:], coins: prices, now: today.addingTimeInterval(100))
        // 25,869,394.68 + 0.40
        XCTAssertEqual(value.amount, 25_869_395)
        XCTAssertEqual(value.priceDate, today)
        XCTAssertNil(value.goldKind)
        XCTAssertTrue(value.missingCoins.isEmpty)
        XCTAssertEqual(Prices.value(of: [holdings[0]], gold: [:], coins: prices, now: today).amount, 25_869_394)
        let partial = Prices.value(of: holdings, gold: [:], coins: ["bitcoin": prices["bitcoin"]!], now: today)
        XCTAssertNil(partial.amount)
        XCTAssertNil(partial.priceDate)
        XCTAssertEqual(partial.missingCoins, ["pepe"])
    }

    func testHugeQuantityCapsWithoutHidingMissingCoins() throws {
        let huge = try XCTUnwrap(Quantity.parse(String(repeating: "9", count: 38)))
        let gold = GoldDay(day: today, buy: 130_000_000, sell: 135_000_000)
        XCTAssertEqual(Prices.value(of: [.gold(chi: huge)], gold: [.sjc: gold], coins: [:], now: today).amount,
                       Portfolio.maximumAmount)
        let tiny = try XCTUnwrap(Quantity.parse("0,00000000000000000000000000000000000001"))
        let exact = Prices.value(of: [.coin(id: "pepe", quantity: huge)], gold: [:],
                                 coins: ["pepe": CoinPrice(vnd: tiny, date: today)], now: today)
        XCTAssertEqual(exact.amount, 0)
        let btc = Holding.coin(id: "bitcoin", quantity: .greatestFiniteMagnitude)
        let coins = ["bitcoin": CoinPrice(vnd: 1_293_469_734, date: today)]
        XCTAssertEqual(Prices.value(of: [btc], gold: [:], coins: coins, now: today).amount, Portfolio.maximumAmount)
        let both = Prices.value(of: [btc, .coin(id: "ethereum", quantity: 1)], gold: [:], coins: coins, now: today)
        XCTAssertNil(both.amount)
        XCTAssertEqual(both.missingCoins, ["ethereum"])
    }
}
