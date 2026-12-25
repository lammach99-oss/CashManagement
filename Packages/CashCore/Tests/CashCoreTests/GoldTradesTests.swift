import CashCore
import Foundation
import XCTest

final class GoldTradesTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_798_045_200) // Midnight in Vietnam

    private func trade(_ order: Int, _ chi: Decimal, _ price: Int64, sell: Bool = false,
                       kind: GoldKind = .sjc, hours: Int = 0, note: String = "") -> GoldTrade {
        GoldTrade(id: "t\(order)", isBuy: !sell, kind: kind, chi: chi, pricePerChi: price,
                  date: day.addingTimeInterval(Double(hours * 3600)), order: order, note: note)
    }

    func testTiedSalesAllocateRoundedProfitByTradeID() throws {
        func sale(_ id: String) -> GoldTrade {
            GoldTrade(id: id, isBuy: false, kind: .sjc, chi: 1, pricePerChi: 101, date: day, order: 3, note: "")
        }
        let rows = [trade(1, 1, 100), trade(2, 1, 101), sale("b"), sale("a")]
        for trades in [rows, Array(rows.reversed())] {
            let ledger = try GoldTrades.ledger(trades, prices: [:])
            XCTAssertEqual(ledger.realisedByTrade, ["a": 1, "b": 0])
        }
    }

    func testPartialSaleUsesWeightedCostAndBuyQuotePerLuong() throws {
        let trades = [trade(1, 2, 100), trade(2, 1, 160), trade(3, 1, 150, sell: true, hours: 24)]
        let result = try GoldTrades.ledger(trades.reversed(), prices: [
            .sjc: GoldDay(day: day, buy: 1_100, sell: 1_500)
        ])
        let position = try XCTUnwrap(result.positions.first)
        XCTAssertEqual(position.chi, 2)
        XCTAssertEqual(position.averagePerChi, 120)
        XCTAssertEqual(position.cost, 240)
        XCTAssertEqual(position.value, 220)
        XCTAssertEqual(position.unrealised, -20)
        XCTAssertEqual(result.unrealised, -20)
        XCTAssertEqual(result.realised, 30)
        XCTAssertEqual(result.realisedByTrade, ["t3": 30])
    }

    func testSameDayBuysFirstThenSalesInEntryOrderWithFractionalProfit() throws {
        // Average 100.5. Two gains of 0.5 should realise one đồng in all.
        let trades = [trade(4, 1, 101, sell: true), trade(1, 1, 100, hours: 23),
                      trade(2, 1, 101, sell: true, hours: 18), trade(3, 1, 101, hours: 21)]
        let sold = try GoldTrades.ledger(trades, prices: [:])
        XCTAssertTrue(sold.positions.isEmpty)
        XCTAssertEqual(sold.unrealised, 0)
        XCTAssertEqual(sold.realisedByTrade, ["t2": 1, "t4": 0])
        XCTAssertEqual(sold.realised, sold.realisedByTrade.values.reduce(0, +))

        let next = try GoldTrades.ledger(trades + [trade(5, 3, 222, hours: 24)], prices: [:])
        XCTAssertEqual(next.positions.first?.averagePerChi, 222)
        XCTAssertEqual(next.positions.first?.cost, 666)
        XCTAssertEqual(next.realised, 1)
        XCTAssertNil(next.positions.first?.value)
        XCTAssertNil(next.positions.first?.unrealised)
        XCTAssertNil(next.unrealised)
    }

    func testKindsUseSeparateCostsAndTheirOwnPrices() throws {
        let trades = [trade(1, 2, 150), trade(2, 2, 80, kind: .ring),
                      trade(3, 1, 140, sell: true), trade(4, 1, 100, sell: true, kind: .ring)]
        let sjc = GoldDay(day: day, buy: 1_700, sell: 1_800)
        let ring = GoldDay(day: day, buy: 700, sell: 900)
        let result = try GoldTrades.ledger(trades, prices: [.sjc: sjc, .ring: ring])
        XCTAssertEqual(result.positions.map(\.kind), [.sjc, .ring])
        XCTAssertEqual(result.positions.map(\.cost), [150, 80])
        XCTAssertEqual(result.positions.compactMap(\.value), [170, 70])
        XCTAssertEqual(result.unrealised, 10)
        XCTAssertEqual(result.realisedByTrade, ["t3": -10, "t4": 20])
        XCTAssertEqual(result.realised, 10)
        let fallback = try GoldTrades.ledger(trades, prices: [.ring: ring])
        XCTAssertEqual(fallback.positions.compactMap(\.value), [70, 70])
    }

    func testQuoteSourceAndThreeDayFallbackAreSharedByWalletAndPositions() throws {
        let old = GoldDay(day: day, buy: 1_000, sell: 1_200)
        let newer = GoldDay(day: day.addingTimeInterval(86_400), buy: 900, sell: 950)
        let prices: [GoldKind: GoldDay] = [.sjc: old, .ring: newer]
        let now = day.addingTimeInterval(3 * 86_400)
        XCTAssertEqual(Prices.goldQuote(for: .sjc, prices: prices, now: now.addingTimeInterval(-1))?.kind, .sjc)
        let trades = [trade(1, 1, 75), trade(2, 2, 75, kind: .ring)]
        let ledger = try GoldTrades.ledger(trades, prices: prices, now: now)
        XCTAssertEqual(ledger.positions.compactMap { $0.quote?.kind }, [.ring, .ring])
        XCTAssertEqual(ledger.positions.compactMap { $0.quote?.price.day }, [newer.day, newer.day])
        XCTAssertEqual(ledger.positions.compactMap(\.value), [90, 180])
        let wallet = Prices.value(of: [.gold(chi: 1)], gold: prices, coins: [:], now: now)
        XCTAssertEqual(wallet.goldKind, ledger.positions.first?.quote?.kind)
        XCTAssertEqual(wallet.amount, ledger.positions.first?.value)
        XCTAssertEqual(Prices.goldQuote(for: .ring, prices: [.ring: old, .sjc: newer], now: now)?.kind, .sjc)
        XCTAssertEqual(Prices.goldQuote(for: .ring, prices: [.sjc: old], now: now)?.price, old)
        XCTAssertNil(Prices.goldQuote(for: .ring, prices: [:], now: now))
        XCTAssertEqual(try GoldTrades.roundedTotal(chi: Decimal(1) / 2, pricePerChi: 101), 51)
    }

    func testEditOrDeletionCannotUseALaterPurchaseOrAnotherKindToCoverASale() throws {
        let rest = [trade(2, 2, 100, sell: true, hours: 24), trade(3, 5, 100, hours: 48)]
        XCTAssertNoThrow(try GoldTrades.ledger(rest + [trade(1, 2, 100)], prices: [:]))
        for change in [[], [trade(1, 1, 100)], [trade(1, 2, 100, kind: .ring)], [trade(1, 2, 100, hours: 48)]] {
            XCTAssertThrowsError(try GoldTrades.ledger(rest + change, prices: [:])) { error in
                XCTAssertTrue(error.localizedDescription.contains("SJC"))
                XCTAssertTrue(error.localizedDescription.contains("25/12/2026"))
            }
        }
    }

    func testHugeInvalidAndTinyQuantities() throws {
        for chi in [Decimal.nan, 0, -1, .greatestFiniteMagnitude, Decimal(Int64.max)] {
            XCTAssertThrowsError(try GoldTrades.ledger([trade(1, chi, 10)], prices: [:]))
        }
        XCTAssertThrowsError(try GoldTrades.ledger([trade(1, 1, 0)], prices: [:]))
        let tiny = try XCTUnwrap(Quantity.parse("0,00000000000000000001"))
        let result = try GoldTrades.ledger([trade(1, tiny, 13_000_000)], prices: [:])
        XCTAssertEqual(result.positions.first?.chi, tiny)
        XCTAssertEqual(result.positions.first?.averagePerChi, 13_000_000)
        XCTAssertEqual(result.positions.first?.cost, 0)
        let sale = trade(2, tiny, 13_000_000, sell: true)
        let full = try GoldTrades.ledger([trade(1, tiny, 13_000_000), sale], prices: [:])
        XCTAssertTrue(full.positions.isEmpty)
        XCTAssertThrowsError(try GoldTrades.ledger([trade(1, 1, 100), sale,
                                                   trade(3, 1, 100, sell: true)], prices: [:]))
        let big = try GoldTrades.ledger([trade(1, 1_000_000_000, 1_000_000)], prices: [:])
        XCTAssertEqual(big.positions.first?.cost, 1_000_000_000_000_000)
    }

    func testPriceIncreaseCannotMakeAnExistingBookUnreadable() throws {
        let trades = [trade(1, 1_000_000_000_000, 1)]
        let price = GoldDay(day: day, buy: 130_000_000, sell: 140_000_000)
        let result = try GoldTrades.ledger(trades, prices: [.sjc: price])
        XCTAssertEqual(result.positions.first?.value, Int64.max)
        XCTAssertEqual(result.unrealised, Int64.max)
        XCTAssertEqual(result.positions.first?.cost, 1_000_000_000_000)
    }

    func testRepeatingAverageAndPartialLossLeaveNoCostAfterFullSale() throws {
        let trades = [trade(1, 2, 100), trade(2, 1, 101), trade(3, 1, 100, sell: true),
                      trade(4, 1, 100, sell: true), trade(5, 1, 100, sell: true)]
        let result = try GoldTrades.ledger(trades, prices: [:])
        XCTAssertEqual(result.realised, -1)
        XCTAssertEqual(result.realisedByTrade, ["t3": 0, "t4": -1, "t5": 0])
        XCTAssertTrue(result.positions.isEmpty)
    }

    func testPositiveGoldQuantityCannotRoundToAnInvalidZeroOnExport() throws {
        let chi = try XCTUnwrap(Quantity.parse("0,00001"))
        let book = try SheetGold(trades: [trade(1, chi, 100_000)], prices: [:], deletedIDs: [])
        let data = try JSONEncoder().encode(book)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try XCTUnwrap(json["trades"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["chi"] as? Double, 0.00001)
        XCTAssertEqual(json["sjc"] as? Double, 0.00001)
    }

    func testGoldExportIncludesRoundedNumbersRedactedNoteAndExplicitDeletions() throws {
        let chi = try XCTUnwrap(Quantity.parse("1,23456"))
        let trades = [trade(1, chi, 100_000, note: "TK: 123456\nGửi 123456789"),
                      trade(2, 1, 101_000, sell: true)]
        let gold = try SheetGold(trades: trades, prices: [:], deletedIDs: ["removed"])
        let payload = SheetPayload(token: "sample", notices: [], assets: [], deletedIDs: [], gold: gold)
        let data = try JSONEncoder().encode(payload)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let book = try XCTUnwrap(json["gold"] as? [String: Any])
        XCTAssertEqual(book["deletedIDs"] as? [String], ["removed"])
        XCTAssertEqual(book["realised"] as? Int, 1_000)
        XCTAssertNil(book["unrealised"])
        XCTAssertEqual(book["sjc"] as? Double, 0.2346)
        let rows = try XCTUnwrap(book["trades"] as? [[String: Any]])
        XCTAssertEqual(rows[0]["note"] as? String, "Gửi ••••6789")
        XCTAssertEqual(rows[0]["date"] as? String, "2026-12-24")
        XCTAssertEqual(rows[0]["chi"] as? Double, 1.2346)
        XCTAssertEqual(rows[0]["total"] as? Int, 123_456)
        XCTAssertNil(rows[0]["realised"])
        XCTAssertEqual(rows[1]["realised"] as? Int, 1_000)
    }
}
