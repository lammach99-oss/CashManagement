import Foundation

public enum GoldKind: String, CaseIterable, Codable, Hashable {
    case sjc = "SJL1L10", ring = "SJ9999"
}

public struct GoldDay: Equatable, Hashable {
    public let day: Date
    public let buy: Int64
    public let sell: Int64

    public init(day: Date, buy: Int64, sell: Int64) {
        self.day = day
        self.buy = buy
        self.sell = sell
    }
}

public struct Coin: Hashable, Identifiable {
    public let id: String
    public let symbol: String
    public let name: String
}

public enum Coins {
    public static let all: [Coin] = [
        Coin(id: "bitcoin", symbol: "BTC", name: "Bitcoin"),
        Coin(id: "ethereum", symbol: "ETH", name: "Ethereum"),
        Coin(id: "tether", symbol: "USDT", name: "Tether"),
        Coin(id: "binancecoin", symbol: "BNB", name: "BNB"),
        Coin(id: "solana", symbol: "SOL", name: "Solana"),
        Coin(id: "ripple", symbol: "XRP", name: "XRP"),
        Coin(id: "usd-coin", symbol: "USDC", name: "USD Coin"),
        Coin(id: "tron", symbol: "TRX", name: "TRON"),
        Coin(id: "dogecoin", symbol: "DOGE", name: "Dogecoin"),
        Coin(id: "cardano", symbol: "ADA", name: "Cardano"),
        Coin(id: "bitcoin-cash", symbol: "BCH", name: "Bitcoin Cash"),
        Coin(id: "chainlink", symbol: "LINK", name: "Chainlink"),
        Coin(id: "stellar", symbol: "XLM", name: "Stellar"),
        Coin(id: "monero", symbol: "XMR", name: "Monero"),
        Coin(id: "litecoin", symbol: "LTC", name: "Litecoin"),
        Coin(id: "avalanche-2", symbol: "AVAX", name: "Avalanche"),
        Coin(id: "sui", symbol: "SUI", name: "Sui"),
        Coin(id: "the-open-network", symbol: "TON", name: "Toncoin"),
        Coin(id: "shiba-inu", symbol: "SHIB", name: "Shiba Inu"),
        Coin(id: "polkadot", symbol: "DOT", name: "Polkadot"),
        Coin(id: "uniswap", symbol: "UNI", name: "Uniswap"),
        Coin(id: "aave", symbol: "AAVE", name: "Aave"),
        Coin(id: "near", symbol: "NEAR", name: "NEAR Protocol"),
        Coin(id: "internet-computer", symbol: "ICP", name: "Internet Computer"),
        Coin(id: "pepe", symbol: "PEPE", name: "Pepe")
    ]
}

public enum Holding: Codable, Equatable, Hashable {
    case gold(chi: Decimal)
    case coin(id: String, quantity: Decimal)
}

public enum Quantity {
    public static func parse(_ text: String) -> Decimal? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.range(of: #"^(?:[0-9]+|[1-9][0-9]{0,2}(?:\.[0-9]{3})+)(?:,[0-9]+)?$"#,
                          options: .regularExpression) != nil else { return nil }
        let number = input.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
        // Decimal(string:) accepts prefixes and can silently truncate excess digits.
        let digits = number.filter { $0 != "." }.drop(while: { $0 == "0" })
        guard digits.count <= 38, let value = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN, value > 0 else { return nil }
        return value
    }

    public static func text(_ value: Decimal) -> String {
        var value = value
        return NSDecimalString(&value, Locale(identifier: "en_US_POSIX")).replacingOccurrences(of: ".", with: ",")
    }
}

public struct CoinPrice: Equatable {
    public let vnd: Decimal
    public let date: Date

    public init(vnd: Decimal, date: Date) {
        self.vnd = vnd
        self.date = date
    }
}

public enum Prices {
    public static func refreshDue(now: Date, lastSuccess: Date?,
                                  requested: Set<String>, covered: Set<String>, stored: Set<String>,
                                  failure: (date: Date, limited: Bool, repeated: Bool)?, force: Bool) -> Bool {
        if force { return true }
        if let failure {
            let elapsed = now.timeIntervalSince(failure.date)
            return elapsed < 0 || elapsed >= (failure.limited || failure.repeated ? 300 : 60)
        }
        guard let lastSuccess, requested.isSubset(of: covered), requested.isSubset(of: stored) else { return true }
        let age = now.timeIntervalSince(lastSuccess)
        return age < 0 || age >= 600
    }

    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
        return calendar
    }

    // Malformed entries must not prevent decoding the rest of a response.
    private struct Entry<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    private struct History: Decodable {
        let success: Bool
        let type: GoldKind
        let history: [Entry<Row>]

        struct Row: Decodable {
            let date: String
            let prices: [String: Quote]
        }

        struct Quote: Decodable {
            let buy: Int64
            let sell: Int64
        }
    }

    public static func goldDays(_ data: Data, kind: GoldKind, through now: Date = .distantFuture) throws -> [GoldDay] {
        let result = try JSONDecoder().decode(History.self, from: data)
        guard result.success, result.type == kind else { throw CocoaError(.coderReadCorrupt) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyy-MM-dd"
        var days = [Date: GoldDay]()
        for entry in result.history {
            guard let row = entry.value, let quote = row.prices[kind.rawValue],
                  quote.buy >= 10_000_000, quote.buy <= quote.sell, quote.sell <= 1_000_000_000,
                  let day = format.date(from: row.date), format.string(from: day) == row.date,
                  day <= now, days[day] == nil else { continue }
            days[day] = GoldDay(day: day, buy: quote.buy, sell: quote.sell)
        }
        return days.values.sorted { $0.day < $1.day }
    }

    private struct CoinQuote: Decodable {
        let vnd: Decimal
        let last_updated_at: Int64
    }

    public static func coinPrices(_ data: Data, ids: Set<String>,
                                  through now: Date = .distantFuture) throws -> [String: CoinPrice] {
        let result = try JSONDecoder().decode([String: Entry<CoinQuote>].self, from: data)
        var prices = [String: CoinPrice]()
        for id in ids {
            guard let quote = result[id]?.value, !quote.vnd.isNaN, quote.vnd > 0,
                  quote.last_updated_at > 0 else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(quote.last_updated_at))
            guard date <= now else { continue }
            prices[id] = CoinPrice(vnd: quote.vnd, date: date)
        }
        return prices
    }
}

public struct GoldQuote: Hashable {
    public let kind: GoldKind
    public let price: GoldDay
}

extension Prices {
    static let goldFallbackDays = 3

    public static func goldQuote(for kind: GoldKind, prices: [GoldKind: GoldDay], now: Date) -> GoldQuote? {
        let other: GoldKind = kind == .sjc ? .ring : .sjc
        guard let own = prices[kind] else { return prices[other].map { GoldQuote(kind: other, price: $0) } }
        let calendar = Self.calendar
        let age = calendar.dateComponents([.day], from: own.day, to: calendar.startOfDay(for: now)).day ?? 0
        if age >= goldFallbackDays, let newer = prices[other], newer.day > own.day {
            return GoldQuote(kind: other, price: newer)
        }
        return GoldQuote(kind: kind, price: own)
    }

    /// Use the oldest contributing timestamp so a partial refresh cannot disguise a stale quote.
    public static func value(of holdings: [Holding], gold: [GoldKind: GoldDay],
                             coins: [String: CoinPrice], now: Date)
        -> (amount: Int64?, priceDate: Date?, goldKind: GoldKind?, missingCoins: [String]) {
        let limit = Decimal(Portfolio.maximumAmount)
        var total = Decimal.zero
        var oldest: Date?
        var kind: GoldKind?
        var missingGold = false
        var missingCoins = [String]()
        for holding in holdings {
            var quantity: Decimal
            var unit: Decimal
            let date: Date
            switch holding {
            case .gold(let chi):
                guard let quote = goldQuote(for: .sjc, prices: gold, now: now) else {
                    missingGold = true
                    continue
                }
                kind = quote.kind
                quantity = chi
                unit = Decimal(quote.price.buy) / 10
                date = quote.price.day
            case .coin(let id, let count):
                guard let quote = coins[id] else {
                    if !missingCoins.contains(id) { missingCoins.append(id) }
                    continue
                }
                quantity = count
                unit = quote.vnd
                date = quote.date
            }
            guard !quantity.isNaN, quantity > 0, !unit.isNaN, unit > 0 else { return (nil, nil, kind, missingCoins) }
            oldest = min(oldest ?? date, date)
            // A very large quantity may still be worth less than one đồng for a tiny unit price.
            if (quantity >= limit && unit >= 1) || (unit >= limit && quantity >= 1) {
                total = limit
                continue
            }
            var product = Decimal.zero
            switch NSDecimalMultiply(&product, &quantity, &unit, .down) {
            case .overflow: total = limit
            case .underflow: continue
            default: total = min(limit, total + min(limit, product))
            }
        }
        guard !missingGold, missingCoins.isEmpty, let oldest else { return (nil, nil, kind, missingCoins) }
        var whole = Decimal.zero
        NSDecimalRound(&whole, &total, 0, .down)
        return (NSDecimalNumber(decimal: whole).int64Value, oldest, kind, [])
    }
}
