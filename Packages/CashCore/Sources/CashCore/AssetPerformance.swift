import Foundation

public struct MoneyFlow {
    public let date: Date
    public let amount: Int64

    public init(date: Date, amount: Int64) {
        self.date = date
        self.amount = amount
    }
}

public struct AssetChange {
    public enum State: Equatable {
        case typed(Int64)
        case holdings([Holding])

        public var holdings: [Holding] {
            if case .holdings(let items) = self { return items }
            return []
        }
    }

    // Keep both terms, so rounding happens only when the share is applied to cost.
    public struct Sale: Codable, Equatable {
        fileprivate let sold: Decimal
        fileprivate let total: Decimal

        public init?(from previous: [Holding], to next: [Holding], prices: [String: CoinPrice]) {
            var old = [String: Decimal](), remaining = [String: Decimal]()
            for case let .coin(id, count) in previous { old[id, default: 0] += count }
            for case let .coin(id, count) in next { remaining[id, default: 0] += count }
            var sold = Decimal.zero, total = Decimal.zero
            if !old.isEmpty && remaining.isEmpty {
                self.sold = 1
                self.total = 1
                return
            }
            // Coins received in a swap keep their share of the cost. Only the part paid out in cash is sold.
            let ids = Set(old.keys).union(remaining.keys)
            for id in ids {
                guard let unit = ids.count == 1 ? Decimal(1) : prices[id]?.vnd, unit > 0 else { return nil }
                let count = old[id] ?? 0
                total += count * unit
                sold += (count - (remaining[id] ?? 0)) * unit
            }
            guard total > 0, sold <= total else { return nil }
            self.sold = max(0, sold)
            self.total = total
        }

        public var isValid: Bool { !sold.isNaN && !total.isNaN && total > 0 && sold >= 0 && sold <= total }
    }

    public static func hasHeldCoins(_ changes: [AssetChange]) -> Bool {
        changes.contains { change in
            change.state.holdings.contains { if case .coin = $0 { return true }; return false }
        }
    }

    public let date: Date
    public let state: State
    public let moved: Int64
    public let before: Int64?
    public let sale: Sale?

    public init(date: Date, state: State, moved: Int64 = 0, before: Int64? = nil, sale: Sale? = nil) {
        self.date = date
        self.state = state
        self.moved = moved
        self.before = before
        self.sale = sale
    }
}

public struct AssetPerformance {
    public struct Point: Equatable {
        public let day: Date
        public let value: Int64
        public let capital: Int64?
        public let quoted: Bool
    }

    public struct Day: Equatable {
        public let day: Date
        public let value: Int64
        public let moved: Int64
        public let gain: Int64
        public let percent: Double?
    }

    public struct Summary: Equatable {
        public let value: Int64?
        public let capital: Int64?
        public let profit: Int64?
        public let roi: Double?
        public let realised: Int64?
    }

    public let points: [Point]
    public let days: [Day]
    public let summary: Summary
    public let missingCoins: Set<String>

    private struct Cost {
        var capital: Int128
        var realised: Int128 = 0

        mutating func move(_ amount: Int64, before: Int64?, sale: AssetChange.Sale?) -> Bool {
            guard amount < 0 else { capital += Int128(amount); return true }
            let out = -Int128(amount)
            let removed: Int128
            if let sale {
                guard sale.isValid, let cost = Decimal(string: String(capital)) else { return false }
                let rounded = GoldTrades.rounded(cost * sale.sold / sale.total)
                guard let part = Int128(rounded.description), (0...capital).contains(part) else { return false }
                removed = part
            } else {
                guard let before else { return false }
                let basis = Int128(before)
                if out >= basis {
                    removed = capital
                } else {
                    let share = basis.dividingFullWidth(capital.multipliedFullWidth(by: out))
                    removed = share.quotient + (share.remainder * 2 >= basis ? 1 : 0)
                }
            }
            capital -= removed
            realised += out - removed
            return true
        }
    }

    public init(changes: [AssetChange], postings: [MoneyFlow] = [], opening: MoneyFlow? = nil, openingBalance: Int64? = nil,
                bank: [BalanceReading] = [], prices: [String: [CoinDay]] = [:],
                live: [String: CoinPrice] = [:], gold: [GoldKind: [GoldDay]] = [:],
                range: NetWorthSeries.Range, today: Date) {
        let calendar = Prices.calendar
        let end = calendar.startOfDay(for: today)
        let completed = CoinHistory.lastCompleted(at: today)
        let earliest = completed.addingTimeInterval(-364 * 86_400)
        var rows = changes
        if let opening, let index = rows.indices.min(by: { rows[$0].date < rows[$1].date }),
           case .holdings = rows[index].state,
           calendar.startOfDay(for: opening.date) <= calendar.startOfDay(for: rows[index].date) {
            let first = rows[index]
            // A recorded first payment and its opening refer to the same purchase.
            rows[index] = AssetChange(date: min(first.date, opening.date), state: first.state,
                                      moved: first.moved == 0 ? opening.amount : first.moved,
                                      before: opening.date < first.date ? nil : first.before)
        }
        // On ties a reading already includes the posting, and the bank wins over a typed reading.
        rows += Portfolio.bankTimeline(bank).map { AssetChange(date: $0.date, state: .typed($0.amount)) }
        // Without a balance before the first reading, older postings say nothing about the value of their day.
        let origin = rows.min { $0.date < $1.date }.flatMap { $0.before == nil ? $0.date : nil } ?? .distantPast
        var events = postings.filter { $0.date > origin }.map { (date: $0.date, amount: $0.amount, change: Optional<AssetChange>.none) }
        events += rows.map { ($0.date, $0.moved, Optional($0)) }
        events.sort { $0.date < $1.date }
        var quotes = [Date: [String: CoinPrice]]()
        for (id, series) in prices {
            for quote in series { quotes[quote.day, default: [:]][id] = CoinPrice(vnd: quote.vnd, date: quote.day) }
        }
        quotes[end] = live
        var metals = [Date: [GoldKind: GoldDay]]()
        for (kind, series) in gold {
            for quote in series { metals[quote.day, default: [:]][kind] = quote }
        }
        var currentGold = [GoldKind: GoldDay]()
        var history = History()
        var cost = opening.map { Cost(capital: Int128($0.amount)) }
        let start = opening?.date ?? .distantFuture
        var total = Int128(0)
        var holdings = [Holding]()
        var known = false
        // The typed capital already accounts for the balance of its moment, also when an older entry changes later.
        // Until the next reading, the cost follows the balance the owner saw: the replayed one plus this difference.
        var counted = openingBalance
        var early = Int128(0)
        func settleOpening() {
            defer { counted = nil }
            guard let balance = counted, known, holdings.isEmpty else { return }
            // Only a reading that recorded another balance shows the entry was still there. Otherwise it is simply gone.
            var replayed = total
            for event in events.drop(while: { $0.date <= start }) {
                guard let change = event.change else { replayed += Int128(event.amount); continue }
                if let captured = change.before, Int128(captured) != max(0, replayed) {
                    early = Int128(balance) - max(0, total)
                }
                return
            }
        }
        func pay(_ amount: Int64, before: Int64?, sale: AssetChange.Sale? = nil, typed: Bool) {
            // Capital written for an empty card is what the first deposit brings, not an addition to it.
            if typed && before == 0 && amount > 0 { cost?.capital = 0 }
            if cost?.move(amount, before: before, sale: sale) == false { cost = nil }
        }
        var missing = Set<String>()
        var index = 0
        var day = calendar.startOfDay(for: min(events.first?.date ?? end, end))
        for (date, updates) in metals.sorted(by: { $0.key < $1.key }) where date < day {
            currentGold.merge(updates) { _, new in new }
        }
        var quoted = true
        var empty = false
        while day <= end {
            let next = calendar.date(byAdding: .day, value: 1, to: day)!
            defer { day = next }
            if let updates = metals[day] { currentGold.merge(updates) { _, new in new } }
            var net = Int128(0), added = Int128(0)
            var initial: Int64?
            while index < events.count && events[index].date < next {
                let event = events[index]
                index += 1
                let change = event.change
                var before = holdings.isEmpty ? Int64(clamping: max(0, total)) : change?.before
                if !holdings.isEmpty && before == nil && event.amount < 0 && change?.sale == nil {
                    before = Prices.value(of: holdings, gold: currentGold, coins: quotes[day] ?? [:], now: day).amount
                }
                var moved = event.amount
                let typed = holdings.isEmpty && known
                if event.date > start { settleOpening() }
                // A later absolute reading covers any correction to an older posting.
                // Reconcile the covered difference as cash, so it cannot turn into a return.
                if typed, let captured = change?.before, let replayed = before {
                    let gap = Int64(clamping: Int128(captured) - Int128(replayed))
                    if event.date > start {
                        let paid = Int64(clamping: Int128(gap) - early)
                        pay(paid, before: Int64(clamping: Int128(captured) - Int128(paid)), typed: true)
                        early = 0
                    }
                    net += Int128(gap)
                    added += Int128(max(0, gap))
                    before = captured
                }
                if change == nil && holdings.isEmpty {
                    // Deleting a deposit can leave a negative raw sum. Only the visible delta moved.
                    let previous = max(0, total)
                    total += Int128(moved)
                    moved = Int64(clamping: max(0, total) - previous)
                }
                if event.date > start {
                    let seen = typed ? before.map { Int64(clamping: Int128($0) + early) } : before
                    pay(moved, before: seen, sale: change?.sale, typed: typed)
                }
                if change != nil { early = 0 }
                net += Int128(moved)
                added += Int128(max(0, moved))
                guard let change else { known = true; continue }
                if !holdings.isEmpty && history.points.isEmpty && initial == nil && net == Int128(moved) {
                    initial = change.before
                }
                holdings = change.state.holdings
                if case .typed(let amount) = change.state {
                    if !known { initial = change.before ?? Int64(clamping: Int128(amount) - net) }
                    total = Int128(amount)
                    if amount == 0 && event.date > start { cost?.capital = 0 }
                }
                known = true
            }
            let value: Int64
            if holdings.isEmpty {
                value = Int64(clamping: max(0, total))
                quoted = known
            } else {
                let result = Prices.value(of: holdings, gold: currentGold, coins: quotes[day] ?? [:], now: day)
                if (earliest...completed).contains(day) { missing.formUnion(result.missingCoins) }
                quoted = result.amount != nil
                if !quoted && history.points.isEmpty && day < earliest { continue }
                let previous = history.points.last?.value
                if !quoted && previous == nil && net == 0 && day < end { continue }
                value = result.amount ?? Int64(clamping: Int128(previous ?? initial ?? 0) + net)
            }
            if start < next { settleOpening() }
            empty = quoted && value == 0 && holdings.isEmpty && start < next
            if empty && early == 0 { cost?.capital = 0 }
            let capital = start < next ? cost.map { empty ? 0 : Int64(clamping: $0.capital) } : nil
            history.append(day, value: value, capital: capital, net: net, added: added, firstBalance: initial, quoted: quoted)
        }
        let capital = start <= today ? cost.map { empty ? 0 : $0.capital } : nil
        let profit = quoted ? capital.map { Int128(history.points.last?.value ?? 0) - $0 } : nil
        self.init(history, capital: capital, profit: profit,
                  realised: capital == nil ? nil : cost.map { Int64(clamping: $0.realised) },
                  range: range, end: end, calendar: calendar, quoted: quoted, missing: missing)
    }

    private struct History {
        var points = [Point]()
        var days = [Day]()

        mutating func append(_ day: Date, value: Int64, capital: Int64?, net: Int128, added: Int128,
                             firstBalance: Int64? = nil, quoted: Bool = true) {
            // A first reading without a cash movement establishes the opening balance.
            let initial = points.isEmpty && added == 0 && net == 0
            // Money taken out of an unknown balance is not a gain either.
            let unknown = Int64(clamping: max(0, Int128(value) - net))
            let opening = points.last?.value ?? firstBalance ?? (initial ? value : added == 0 ? unknown : 0)
            let gain = Int128(value) - Int128(opening) - net
            let base = initial ? 0 : Int128(opening) + added
            let percent = base > 0 ? Double(gain) * 100 / Double(base) : nil
            days.append(Day(day: day, value: value, moved: Int64(clamping: net),
                            gain: Int64(clamping: gain), percent: percent))
            points.append(Point(day: day, value: value, capital: capital, quoted: quoted))
        }
    }

    private init(_ history: History, capital: Int128?, profit: Int128?, realised: Int64?,
                 range: NetWorthSeries.Range, end: Date, calendar: Calendar, quoted: Bool = true,
                 missing: Set<String> = []) {
        missingCoins = missing
        let roi: Double?
        if let capital, capital > 0, let profit {
            roi = Double(profit) * 100 / Double(capital)
        } else {
            roi = nil
        }
        summary = Summary(value: quoted ? history.points.last?.value : nil, capital: capital.map { Int64(clamping: $0) },
                          profit: profit.map { Int64(clamping: $0) }, roi: roi, realised: realised)
        let start = range == .all ? Date.distantPast
            : calendar.date(byAdding: .month, value: -range.rawValue, to: end) ?? .distantPast
        days = Array(history.days.reversed().prefix { $0.day >= start })
        var known = history.points.filter { $0.day >= start }
        if known.first?.day != start, let prior = history.points.last(where: { $0.day < start }) {
            known.insert(Point(day: start, value: prior.value, capital: prior.capital, quoted: prior.quoted), at: 0)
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
            return Point(day: day, value: point.value, capital: point.capital, quoted: point.quoted)
        }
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
                                realised: ledger.realised, range: range, end: end, calendar: calendar,
                                quoted: ledger.unrealised != nil)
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
