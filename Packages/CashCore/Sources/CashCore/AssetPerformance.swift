import Foundation

public struct MoneyFlow {
    public let date: Date
    public let amount: Int64
    public let before: Int64?
    public let isOpening: Bool
    public let isPurchase: Bool

    fileprivate var movesMoney: Bool { !isOpening || isPurchase }

    public init(date: Date, amount: Int64, before: Int64? = nil, isOpening: Bool = false, isPurchase: Bool = false) {
        self.isPurchase = isPurchase
        self.isOpening = isOpening || isPurchase
        self.date = date
        self.amount = amount
        self.before = before
    }
}

public struct AssetPerformance {
    public struct Point: Equatable {
        public let day: Date
        public let value: Int64
        public let capital: Int64?
    }

    public struct Day: Equatable {
        public let day: Date
        public let gain: Int64
        public let percent: Double?
    }

    public struct Summary: Equatable {
        public let value: Int64
        public let capital: Int64?
        public let profit: Int64?
        public let roi: Double?
        public let realised: Int64?
    }

    public let points: [Point]
    public let days: [Day]
    public let summary: Summary

    public init(values: [(day: Date, value: Int64)], flows: [MoneyFlow], tracksCapital: Bool,
                range: NetWorthSeries.Range, today: Date, calendar: Calendar) {
        self.init(values: values, flows: flows, tracksCapital: tracksCapital, carryUnquoted: false,
                  range: range, today: today, calendar: calendar)
    }

    private init(values: [(day: Date, value: Int64)], flows: [MoneyFlow], tracksCapital: Bool, carryUnquoted: Bool,
                 range: NetWorthSeries.Range, today: Date, calendar: Calendar) {
        let end = calendar.startOfDay(for: today)
        var readings = [Date: Int64]()
        for row in values.sorted(by: { $0.day < $1.day }) {
            let day = calendar.startOfDay(for: row.day)
            if day <= end { readings[day] = row.value }
        }
        let moves = flows.filter { $0.isOpening || $0.amount != 0 }.sorted { $0.date < $1.date }
        let grouped = Dictionary(grouping: moves) { calendar.startOfDay(for: $0.date) }
        let dates = Set(readings.keys).union(grouped.keys).union([end])
        var history = History()
        var tracking = tracksCapital
        var capital: Int128 = 0
        var realised: Int128 = 0
        for day in dates.sorted() where day <= end {
            let movements = grouped[day] ?? []
            let initial = movements.first(where: { $0.movesMoney })?.before
            var balance = Int128(history.points.last?.value ?? 0)
            var added: Int128 = 0
            var net: Int128 = 0
            for flow in movements {
                let amount = Int128(flow.amount)
                if flow.isOpening {
                    // A first purchase also moves money. A typed opening only resets cost.
                    capital = flow.isPurchase ? 0 : amount
                    realised = 0
                    tracking = true
                    if !flow.isPurchase { continue }
                }
                let before = flow.before.map { Int128($0) } ?? balance
                balance = before + amount
                net += amount
                if amount > 0 { added += amount }
                guard tracking else { continue }
                if amount > 0 {
                    capital += amount
                } else {
                    let out = -amount
                    let removed: Int128
                    if out >= before {
                        removed = capital
                    } else {
                        // Even when several deposits exceed Int64, round the cost once, then use its complement.
                        let share = before.dividingFullWidth(capital.multipliedFullWidth(by: out))
                        removed = share.quotient + (share.remainder * 2 >= before ? 1 : 0)
                    }
                    capital -= removed
                    realised += out - removed
                }
            }
            // Execution prices determine withdrawn capital, never a return on an unquoted day.
            let carried = Int128(history.points.last?.value ?? initial ?? 0) + net
            let value = readings[day] ?? Int64(clamping: carryUnquoted ? carried : balance)
            history.append(day, value: value, capital: tracking ? Int64(clamping: capital) : nil,
                           net: net, added: added, firstBalance: initial)
        }
        let profit = Int128(history.points.last?.value ?? 0) - capital
        self.init(history, capital: tracking ? capital : nil, profit: tracking ? profit : nil,
                  realised: tracking ? Int64(clamping: realised) : nil,
                  range: range, end: end, calendar: calendar)
    }

    private struct History {
        var points = [Point]()
        var days = [Day]()

        mutating func append(_ day: Date, value: Int64, capital: Int64?, net: Int128, added: Int128,
                             firstBalance: Int64? = nil) {
            // A first reading without a cash movement establishes the opening balance.
            let initial = points.isEmpty && added == 0 && net == 0
            let opening = points.last?.value ?? firstBalance ?? (initial ? value : 0)
            let gain = Int128(value) - Int128(opening) - net
            let base = initial ? 0 : Int128(opening) + added
            let percent = base > 0 ? Double(gain) * 100 / Double(base) : nil
            days.append(Day(day: day, gain: Int64(clamping: gain), percent: percent))
            points.append(Point(day: day, value: value, capital: capital))
        }
    }

    private init(_ history: History, capital: Int128?, profit: Int128?, realised: Int64?,
                 range: NetWorthSeries.Range, end: Date, calendar: Calendar) {
        let roi: Double?
        if let capital, capital > 0, let profit {
            roi = Double(profit) * 100 / Double(capital)
        } else {
            roi = nil
        }
        summary = Summary(value: history.points.last?.value ?? 0, capital: capital.map { Int64(clamping: $0) },
                          profit: profit.map { Int64(clamping: $0) }, roi: roi, realised: realised)
        let start = range == .all ? Date.distantPast
            : calendar.date(byAdding: .month, value: -range.rawValue, to: end) ?? .distantPast
        days = Array(history.days.reversed().prefix { $0.day >= start })
        var known = history.points.filter { $0.day >= start }
        if known.first?.day != start, let prior = history.points.last(where: { $0.day < start }) {
            known.insert(Point(day: start, value: prior.value, capital: prior.capital), at: 0)
        }
        points = Self.sample(known, calendar: calendar)
    }

    private static func sample(_ known: [Point], calendar: Calendar) -> [Point] {
        guard let first = known.first, let last = known.last, first.day < last.day else { return known }
        var dates: Set<Date> = [first.day, last.day]
        if let low = known.min(by: { $0.value < $1.value }) { dates.insert(low.day) }
        if let high = known.max(by: { $0.value < $1.value }) { dates.insert(high.day) }
        let changes = zip(known, known.dropFirst()).compactMap { a, b -> Date? in
            a.capital != b.capital && !dates.contains(b.day) ? b.day : nil
        }
        let slots = 120 - dates.count
        if changes.count <= slots {
            dates.formUnion(changes)
        } else {
            for i in 0..<slots {
                dates.insert(changes[i * (changes.count - 1) / (slots - 1)])
            }
        }

        // Sample the calendar before filling gaps, even for decades of sparse readings.
        let span = calendar.dateComponents([.day], from: first.day, to: last.day).day ?? 0
        let steps = span < 120 ? span : 121 - dates.count
        if steps > 1 {
            for step in 1..<steps {
                if let day = calendar.date(byAdding: .day, value: step * span / steps, to: first.day) {
                    dates.insert(day)
                }
            }
        }
        var index = 0
        return dates.sorted().map { day in
            while index + 1 < known.count && known[index + 1].day <= day { index += 1 }
            let point = known[index]
            return Point(day: day, value: point.value, capital: point.capital)
        }
    }
}

extension AssetPerformance {
    /// Readings are bases, so even an edit made much later changes all affected closes.
    public static func replay(readings: [(day: Date, base: Int64, readAt: Date?)],
                              postings: [MoneyFlow], calendar: Calendar = Prices.calendar)
        -> (values: [(day: Date, value: Int64)], flows: [MoneyFlow]) {
        var flows = postings.sorted { $0.date < $1.date }
        var values = [(Date, Int64)]()
        var sums: [Int128] = [0]
        for flow in flows { sums.append(sums[sums.count - 1] + Int128(flow.amount)) }
        var start = 0, end = 0
        for row in readings.sorted(by: { $0.day < $1.day }) {
            let day = calendar.startOfDay(for: row.day)
            let anchor = row.readAt ?? .distantPast
            while start > 0 && flows[start - 1].date > anchor { start -= 1 }
            while start < flows.count && flows[start].date <= anchor { start += 1 }
            let base = Int128(row.readAt == nil ? 0 : row.base) - sums[start]
            while end < flows.count && calendar.startOfDay(for: flows[end].date) <= day {
                let entry = flows[end]
                if end >= start && entry.date >= day {
                    flows[end] = MoneyFlow(date: entry.date, amount: entry.amount,
                                           before: Int64(clamping: max(0, base + sums[end])))
                }
                end += 1
            }
            values.append((day, Int64(clamping: max(0, base + sums[max(start, end)]))))
        }
        return (values, flows)
    }

    public static func coins(quantities: [(day: Date, holdings: [Holding])], prices: [String: [CoinDay]],
                             live: [String: CoinPrice], flows: [MoneyFlow], tracksCapital: Bool = true,
                             typed: [(day: Date, value: Int64)] = [],
                             range: NetWorthSeries.Range, today: Date, calendar: Calendar = Prices.calendar) -> AssetPerformance {
        let end = calendar.startOfDay(for: today)
        let flowDays = Set(flows.lazy.filter { $0.movesMoney && $0.amount != 0 }
            .map { calendar.startOfDay(for: $0.date) }.filter { $0 <= end })
        var readings = [Date: [Holding]]()
        for row in quantities.sorted(by: { $0.day < $1.day }) {
            let day = calendar.startOfDay(for: row.day)
            if day <= end { readings[day] = row.holdings }
        }
        let first = readings.keys.min()
        let purchase = flows.first(where: { $0.isPurchase }).map { calendar.startOfDay(for: $0.date) }
        let backfill = purchase ?? (tracksCapital ? flowDays.min() : nil)
        let start = (typed.isEmpty ? backfill : nil) ?? first ?? end
        var quotes = [Date: [String: CoinPrice]]()
        for (id, series) in prices {
            for price in series {
                let day = calendar.startOfDay(for: price.day)
                if day >= start && day < end {
                    quotes[day, default: [:]][id] = CoinPrice(vnd: price.vnd, date: day)
                }
            }
        }
        quotes[end] = live
        var holdings = first.flatMap { readings[$0] } ?? []
        var manual = [Date: Int64]()
        for row in typed { manual[calendar.startOfDay(for: row.day)] = row.value }
        var values = [(day: Date, value: Int64)]()
        for day in Set(quotes.keys).union(readings.keys).union(manual.keys).sorted() {
            if let value = manual[day] {
                holdings = []
                values.append((day, value))
                continue
            }
            if let reading = readings[day] { holdings = reading }
            guard day >= start else { continue }
            if holdings.isEmpty {
                if readings[day] != nil { values.append((day, 0)) }
            } else if let value = Prices.value(of: holdings, gold: [:], coins: quotes[day] ?? [:], now: day).amount {
                values.append((day, value))
            }
        }
        return AssetPerformance(values: values, flows: flows, tracksCapital: tracksCapital && !flowDays.isEmpty,
                                carryUnquoted: true,
                                range: range, today: today, calendar: calendar)
    }
}

extension AssetPerformance {
    public static func gold(trades: [GoldTrade], prices: [GoldKind: [GoldDay]],
                            range: NetWorthSeries.Range, today: Date) throws -> AssetPerformance {
        let calendar = Prices.calendar
        let end = calendar.startOfDay(for: today)
        let trades = trades.filter { calendar.startOfDay(for: $0.date) <= end }
        let grouped = Dictionary(grouping: trades) { calendar.startOfDay(for: $0.date) }
        let start = grouped.keys.min() ?? end
        var quotes = [Date: [GoldKind: GoldDay]]()
        var latest = [GoldKind: GoldDay]()
        for (kind, series) in prices {
            for quote in series where quote.day <= end {
                quotes[quote.day, default: [:]][kind] = quote
                if quote.day >= (latest[kind]?.day ?? .distantPast) { latest[kind] = quote }
            }
        }
        let ledger = try GoldTrades.ledger(trades, prices: latest, now: today)
        let totalCost = ledger.positions.reduce(Int128(0)) { $0 + Int128($1.cost) }
        var history = History()
        var current = [GoldKind: GoldDay]()
        var balances = [GoldKind: GoldBalance]()
        var capital: Int64 = 0
        // Trades older than the first known price open the chart instead of showing a loss of everything.
        var carried = false
        let fallbackDays = quotes.keys.compactMap { calendar.date(byAdding: .day, value: Prices.goldFallbackDays, to: $0) }
        let dates = Set(quotes.keys).union(grouped.keys).union(fallbackDays).union([end])
        for day in dates.sorted() where day <= end {
            if let updates = quotes[day] { current.merge(updates) { _, new in new } }
            guard day >= start else { continue }
            var net: Int128 = 0
            var added: Int128 = 0
            if let moves = grouped[day] {
                for trade in moves.sorted(by: GoldBalance.precedes) {
                    let total = try GoldTrades.roundedTotal(chi: trade.chi, pricePerChi: trade.pricePerChi)
                    net += trade.isBuy ? Int128(total) : -Int128(total)
                    if trade.isBuy { added += Int128(total) }
                    balances[trade.kind, default: GoldBalance()].apply(trade)
                }
                capital = Portfolio.total(balances.values.map(\.roundedCost))
            }
            if history.points.isEmpty && carried { (net, added) = (0, 0) }
            if day == end {
                history.append(day, value: Portfolio.total(ledger.positions.compactMap(\.value)),
                               capital: Int64(clamping: totalCost), net: net, added: added)
                break
            }
            var value: Int128 = 0
            var hasReading = false
            var unpriced = false
            for (kind, balance) in balances where balance.chi > 0 {
                let price = quotes[day]?[kind] ?? Prices.goldQuote(for: kind, prices: current, now: day)?.price
                guard let price else {
                    unpriced = true
                    value += Int128(balance.roundedCost)
                    continue
                }
                if price.day == day { hasReading = true }
                if let own = current[kind], price.day > own.day,
                   calendar.date(byAdding: .day, value: Prices.goldFallbackDays, to: own.day) == day {
                    hasReading = true
                }
                value += Int128(balance.value(at: price.buy))
            }
            if history.points.isEmpty && unpriced {
                carried = true
                continue
            }
            if hasReading || grouped[day] != nil {
                history.append(day, value: Int64(clamping: value), capital: capital, net: net, added: added)
            }
        }
        // The ledger rounds combined unrealised profit independently of each position's value and cost.
        return AssetPerformance(history, capital: totalCost, profit: ledger.unrealised.map { Int128($0) },
                                realised: ledger.realised, range: range, end: end, calendar: calendar)
    }

    // The ledger validates the whole book once. Keep unrounded balances between historical closes.
    private struct GoldBalance {
        var chi = Decimal.zero
        var cost = Decimal.zero

        static func precedes(_ a: GoldTrade, _ b: GoldTrade) -> Bool {
            if a.isBuy != b.isBuy { return a.isBuy }
            return a.order != b.order ? a.order < b.order : a.id < b.id
        }

        mutating func apply(_ trade: GoldTrade) {
            if trade.isBuy {
                cost += trade.chi * Decimal(trade.pricePerChi)
                chi += trade.chi
            } else {
                cost -= chi == trade.chi ? cost : cost / chi * trade.chi
                chi -= trade.chi
            }
        }

        var roundedCost: Int64 {
            NSDecimalNumber(decimal: GoldTrades.rounded(cost)).int64Value
        }

        func value(at buy: Int64) -> Int64 {
            let amount = GoldTrades.rounded(chi * Decimal(buy) / 10)
            return NSDecimalNumber(decimal: min(Decimal(Int64.max), amount)).int64Value
        }
    }
}
