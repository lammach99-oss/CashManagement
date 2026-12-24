import Foundation

public struct SheetGold: Encodable {
    private struct Row: Encodable {
        let id: String
        let date: String
        let isBuy: Bool
        let kind: String
        let chi: Decimal
        let pricePerChi: Int64
        let total: Int64
        let realised: Int64?
        let note: String
    }

    private let trades: [Row]
    private let deletedIDs: [String]
    private let sjc: Decimal
    private let ring: Decimal
    private let cost: Int64
    private let value: Int64?
    private let realised: Int64
    private let unrealised: Int64?

    public init(trades: [GoldTrade], prices: [GoldKind: GoldDay], deletedIDs: [String]) throws {
        let ledger = try GoldTrades.ledger(trades, prices: prices)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Prices.calendar
        format.timeZone = Prices.calendar.timeZone
        format.dateFormat = "yyyy-MM-dd"
        func exportedChi(_ value: Decimal) -> Decimal {
            let rounded = GoldTrades.rounded(value, scale: 4)
            return rounded == 0 ? value : rounded
        }
        self.trades = try trades.map { trade in
            Row(id: trade.id, date: format.string(from: trade.date), isBuy: trade.isBuy,
                kind: trade.kind == .sjc ? "SJC" : "Nhẫn 9999",
                chi: exportedChi(trade.chi), pricePerChi: trade.pricePerChi,
                total: try GoldTrades.roundedTotal(chi: trade.chi, pricePerChi: trade.pricePerChi),
                realised: ledger.realisedByTrade[trade.id], note: SheetNotice.redactedMemo(trade.note))
        }
        self.deletedIDs = deletedIDs
        func quantity(_ kind: GoldKind) -> Decimal {
            exportedChi(ledger.positions.first { $0.kind == kind }?.chi ?? 0)
        }
        sjc = quantity(.sjc)
        ring = quantity(.ring)
        cost = Portfolio.total(ledger.positions.map(\.cost))
        value = ledger.unrealised == nil ? nil : Portfolio.total(ledger.positions.compactMap(\.value))
        realised = ledger.realised
        unrealised = ledger.unrealised
    }
}
