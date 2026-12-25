import Foundation

public struct GoldTrade: Hashable, Identifiable {
    public let id: String
    public let isBuy: Bool
    public let kind: GoldKind
    public let chi: Decimal
    public let pricePerChi: Int64
    public let date: Date
    public let order: Int
    public let note: String

    public init(id: String, isBuy: Bool, kind: GoldKind, chi: Decimal, pricePerChi: Int64,
                date: Date, order: Int, note: String) {
        self.id = id
        self.isBuy = isBuy
        self.kind = kind
        self.chi = chi
        self.pricePerChi = pricePerChi
        self.date = date
        self.order = order
        self.note = note
    }
}

public struct GoldPosition: Hashable {
    public let quote: GoldQuote?
    public let kind: GoldKind
    public let chi: Decimal
    public let cost: Int64
    public let averagePerChi: Int64
    public let value: Int64?
    public let unrealised: Int64?
}

public struct GoldLedger: Equatable {
    public let positions: [GoldPosition]
    public let realised: Int64
    public let realisedByTrade: [String: Int64]
    public let unrealised: Int64?
}

public enum GoldTradeError: LocalizedError {
    case invalid, tooLarge, oversold(GoldKind, Date)

    public var errorDescription: String? {
        switch self {
        case .invalid: return "Hãy nhập số chỉ và đơn giá lớn hơn 0."
        case .tooLarge: return "Số lượng hoặc số tiền vượt quá giới hạn tính toán."
        case .oversold(let kind, let date):
            let parts = Prices.calendar.dateComponents([.day, .month, .year], from: date)
            let name = kind == .sjc ? "SJC" : "nhẫn 9999"
            return "Số vàng \(name) bán ngày \(parts.day!)/\(parts.month!)/\(parts.year!) vượt quá số đang có vào ngày đó."
        }
    }
}

public enum GoldTrades {
    private struct Balance {
        var chi = Decimal.zero
        var cost = Decimal.zero
    }

    static func rounded(_ value: Decimal, scale: Int = 0) -> Decimal {
        var input = value, result = Decimal.zero
        NSDecimalRound(&result, &input, scale, .plain)
        return result
    }

    public static func roundedTotal(chi: Decimal, pricePerChi: Int64) throws -> Int64 {
        guard !chi.isNaN, chi > 0, pricePerChi > 0 else { throw GoldTradeError.invalid }
        return try dong(chi * Decimal(pricePerChi))
    }

    private static func dong(_ value: Decimal) throws -> Int64 {
        let whole = rounded(value)
        guard !whole.isNaN, whole >= Decimal(Int64.min), whole <= Decimal(Int64.max) else {
            throw GoldTradeError.tooLarge
        }
        return NSDecimalNumber(decimal: whole).int64Value
    }

    // A later quote can exceed the display range even for an affordable purchase.
    private static func marketDong(_ value: Decimal) throws -> Int64 {
        if value >= Decimal(Int64.max) { return Int64.max }
        if value <= Decimal(Int64.min) { return Int64.min }
        return try dong(value)
    }

    public static func ledger(_ trades: [GoldTrade], prices: [GoldKind: GoldDay], now: Date = Date()) throws -> GoldLedger {
        let calendar = Prices.calendar
        let ordered = trades.sorted { a, b in
            if !calendar.isDate(a.date, inSameDayAs: b.date) { return a.date < b.date }
            if a.isBuy != b.isBuy { return a.isBuy }
            if a.order != b.order { return a.order < b.order }
            return a.id < b.id
        }
        var balances = [GoldKind: Balance]()
        var profit = Decimal.zero
        var realised: Int64 = 0
        var sales = [String: Int64]()
        for trade in ordered {
            guard !trade.chi.isNaN, trade.chi > 0, trade.pricePerChi > 0 else { throw GoldTradeError.invalid }
            guard trade.chi <= Decimal(Int64.max) else { throw GoldTradeError.tooLarge }
            let amount = trade.chi * Decimal(trade.pricePerChi)
            guard amount <= Decimal(Int64.max) else { throw GoldTradeError.tooLarge }
            var balance = balances[trade.kind, default: Balance()]
            // A tiny sale must never disappear when added to a much larger balance.
            var change = trade.isBuy ? trade.chi : -trade.chi
            var remaining = Decimal.zero
            guard NSDecimalAdd(&remaining, &balance.chi, &change, .plain) == .noError else {
                throw GoldTradeError.tooLarge
            }
            guard remaining >= 0 else { throw GoldTradeError.oversold(trade.kind, trade.date) }
            if trade.isBuy {
                balance.cost += amount
                guard balance.cost <= Decimal(Int64.max) else { throw GoldTradeError.tooLarge }
            } else {
                // A full sale takes the exact residual cost, even for repeating averages.
                let sold = remaining == 0 ? balance.cost : balance.cost / balance.chi * trade.chi
                balance.cost -= sold
                profit += amount - sold
                // Allocate the change in rounded profit so the rows always add up.
                let next = try dong(profit)
                let delta = next.subtractingReportingOverflow(realised)
                guard !delta.overflow, sales[trade.id] == nil else { throw GoldTradeError.tooLarge }
                sales[trade.id] = delta.partialValue
                realised = next
            }
            balance.chi = remaining
            balances[trade.kind] = balance
        }

        var positions = [GoldPosition]()
        var unrealised = Decimal.zero
        for kind in GoldKind.allCases {
            guard let balance = balances[kind], balance.chi > 0 else { continue }
            let quote = Prices.goldQuote(for: kind, prices: prices, now: now)
            let value = quote.map { balance.chi * Decimal($0.price.buy) / 10 }
            let gain = value.map { $0 - balance.cost }
            if let gain { unrealised += gain }
            positions.append(GoldPosition(quote: quote, kind: kind, chi: balance.chi, cost: try dong(balance.cost),
                                          averagePerChi: try dong(balance.cost / balance.chi),
                                          value: try value.map(marketDong), unrealised: try gain.map(marketDong)))
        }
        let total = positions.contains { $0.value == nil } ? nil : try marketDong(unrealised)
        return GoldLedger(positions: positions, realised: realised, realisedByTrade: sales, unrealised: total)
    }
}
