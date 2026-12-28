import CashCore
import Foundation
import SwiftData

@Model
final class StoredAssetFlow {
    @Attribute(.unique) var key: String
    var assetKey: String
    var date: Date
    var amount: Int64
    var before: Int64?
    var isOpening: Bool

    init(key: String = UUID().uuidString, assetKey: String, date: Date, amount: Int64,
         before: Int64? = nil, isOpening: Bool = false) {
        self.key = key
        self.assetKey = assetKey
        self.date = date
        self.amount = amount
        self.before = before
        self.isOpening = isOpening
    }

    // Both devices must address the same purchase even if they entered it offline.
    @MainActor static func openingKey(_ assetKey: String) -> String {
        EntryStore.stableID("asset-opening:" + assetKey)
    }
}

@Model
final class StoredAssetDay {
    #Unique<StoredAssetDay>([\.assetKey, \.day])
    var assetKey: String
    var day: Date
    var value: Int64
    var holdingsData: Data?

    init(assetKey: String, day: Date, value: Int64, holdingsData: Data? = nil) {
        self.assetKey = assetKey
        self.day = day
        self.value = value
        self.holdingsData = holdingsData
    }
}

@Model
final class StoredCoinDay {
    #Unique<StoredCoinDay>([\.coinID, \.day])
    var coinID: String
    var day: Date
    var vnd: String

    init(id: String, quote: CoinDay) {
        coinID = id
        day = quote.day
        vnd = quote.vnd.description
    }

    var quote: CoinDay? {
        guard let value = Decimal(string: vnd, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN, value > 0 else { return nil }
        return CoinDay(day: day, vnd: value)
    }
}

struct AssetHistory {
    enum Kind { case balance, book, coins, typed }

    let kind: Kind
    let performance: AssetPerformance
    let capital: MoneyFlow?
    fileprivate let coinIDs: Set<String>
    fileprivate let usesPrices: Bool
    let pricesMissing: Bool

    @MainActor var pricesLoading: Bool {
        usesPrices && (PriceStore.shared.isRefreshing || !PriceStore.shared.historyLoading.isDisjoint(with: coinIDs))
    }

    @MainActor var priceError: String? {
        let error = coinIDs.sorted().compactMap { PriceStore.shared.historyErrors[$0] }.first
        return error ?? (pricesMissing ? PriceStore.shared.lastError : nil)
    }
}

@MainActor
enum AssetPerformanceStore {
    private static let calendar = Prices.calendar

    private static func kind(_ asset: StoredAsset) throws -> AssetHistory.Kind {
        if asset.role != nil { return .balance }
        if asset.usesGoldTrades { return .book }
        let holdings = try asset.holdings()
        return holdings.onlyCoins ? .coins : .typed
    }

    static func record(_ assets: [AssetSnapshot], day: Date, in context: ModelContext) throws {
        let cards = try context.fetch(FetchDescriptor<StoredAsset>())
        let byID = Dictionary(uniqueKeysWithValues: cards.map { ($0.persistentModelID, $0) })
        let query = FetchDescriptor<StoredAssetDay>(predicate: #Predicate { $0.day == day })
        var rows = [String: StoredAssetDay]()
        for row in try context.fetch(query) {
            guard rows.updateValue(row, forKey: row.assetKey) == nil else { throw AssetError.save }
        }
        for asset in assets where !asset.usesGoldTrades && !asset.hasUnpricedHolding && asset.updatedAt != nil {
            guard let card = byID[asset.id], let key = card.syncKey else { throw AssetError.save }
            if let row = rows[key] {
                if row.value != asset.amount { row.value = asset.amount }
                if row.holdingsData != card.holdingsData { row.holdingsData = card.holdingsData }
            } else {
                context.insert(StoredAssetDay(assetKey: key, day: day, value: asset.amount, holdingsData: card.holdingsData))
            }
        }
    }

    static func deleteHistory(of asset: StoredAsset, in context: ModelContext) throws {
        guard let key = asset.syncKey else { throw AssetError.save }
        let flows = try context.fetch(FetchDescriptor<StoredAssetFlow>(predicate: #Predicate { $0.assetKey == key }))
        let days = try context.fetch(FetchDescriptor<StoredAssetDay>(predicate: #Predicate { $0.assetKey == key }))
        for row in flows { context.delete(row) }
        for row in days { context.delete(row) }
    }

    static func stage(_ amount: Int64, for asset: StoredAsset, at date: Date, newAmount: Int64?,
                      in context: ModelContext) throws {
        guard let key = asset.syncKey, asset.role == nil, !asset.usesGoldTrades, amount != 0,
              (-Portfolio.maximumAmount...Portfolio.maximumAmount).contains(amount) else { throw AssetError.invalidAmount }
        let before = try value(asset, in: context)
        if let newAmount {
            guard let before, newAmount - before == amount else { throw AssetError.invalidAmount }
        }
        context.insert(StoredAssetFlow(assetKey: key, date: date, amount: amount, before: before))
    }

    private static func value(_ asset: StoredAsset, in context: ModelContext) throws -> Int64? {
        let holdings = try asset.holdings()
        if !holdings.isEmpty { return try PriceStore.shared.value(of: holdings, in: context).amount }
        let bank = asset.isAutomatic ? try AssetStore.bankBalance(in: context) : nil
        return asset.wallet(bank: bank).amount
    }

    private static func opening(_ key: String, in context: ModelContext) throws -> StoredAssetFlow? {
        let query = FetchDescriptor<StoredAssetFlow>(predicate: #Predicate { $0.assetKey == key && $0.isOpening })
        let rows = try context.fetch(query)
        guard rows.count <= 1 else { throw AssetError.save }
        return rows.first
    }

    static func setCapital(_ amount: Int64, date: Date? = nil, for id: PersistentIdentifier,
                           in context: ModelContext) throws {
        let asset = try AssetStore.find(id, in: context)
        guard let key = asset.syncKey, (1...Portfolio.maximumAmount).contains(amount) else { throw AssetError.invalidAmount }
        let now = Date()
        let start: Date
        switch try kind(asset) {
        case .balance, .book: throw EntryError.unavailable
        case .typed: start = now
        case .coins:
            guard let date, calendar.startOfDay(for: date) <= now else { throw EntryError.invalidDate }
            start = calendar.startOfDay(for: date)
        }
        let existing = try opening(key, in: context)
        try AfterSave.begin(in: context)
        if let existing {
            existing.date = start
            existing.amount = amount
        } else {
            context.insert(StoredAssetFlow(key: StoredAssetFlow.openingKey(key), assetKey: key,
                                           date: start, amount: amount, isOpening: true))
        }
        try AfterSave.commit(in: context)
    }

    static func removeCapital(for id: PersistentIdentifier, in context: ModelContext) throws {
        let asset = try AssetStore.find(id, in: context)
        guard let key = asset.syncKey, let row = try opening(key, in: context) else { return }
        try AfterSave.begin(in: context)
        context.delete(row)
        try AfterSave.commit(in: context)
    }

    static func load(_ id: PersistentIdentifier, range: NetWorthSeries.Range, in context: ModelContext) throws -> AssetHistory {
        let asset = try AssetStore.find(id, in: context)
        guard let key = asset.syncKey else { throw AssetError.missing }
        let kind = try Self.kind(asset)
        let now = Date(), today = calendar.startOfDay(for: now)
        let prices = PriceStore.shared
        var missing = false
        var ids = Set<String>()
        var capital: MoneyFlow?
        let performance: AssetPerformance
        if kind == .book {
            var series = [GoldKind: [GoldDay]]()
            for code in GoldKind.allCases { series[code] = try prices.goldHistory(code, in: context) }
            performance = try AssetPerformance.gold(trades: GoldTradeStore.trades(in: context), prices: series,
                                                    range: range, today: now)
            missing = performance.summary.profit == nil
        } else {
            let query = FetchDescriptor<StoredAssetDay>(predicate: #Predicate { $0.assetKey == key && $0.day < today },
                                                        sortBy: [SortDescriptor(\.day)])
            let days = try context.fetch(query)
            var flows = [MoneyFlow]()
            if kind != .balance {
                let request = FetchDescriptor<StoredAssetFlow>(predicate: #Predicate { $0.assetKey == key },
                                                               sortBy: [SortDescriptor(\.date), SortDescriptor(\.key)])
                for row in try context.fetch(request) {
                    let purchase = row.isOpening && kind == .coins
                    let flow = MoneyFlow(date: purchase ? calendar.startOfDay(for: row.date) : row.date,
                                         amount: row.amount, before: row.before, isOpening: row.isOpening && !purchase)
                    if row.isOpening {
                        guard capital == nil else { throw AssetError.save }
                        capital = flow
                    } else { flows.append(flow) }
                }
                if let capital {
                    if kind == .coins { flows.removeAll { $0.date < capital.date } }
                    flows.insert(capital, at: 0)
                }
            }
            if kind == .coins {
                let quantities = try coinQuantities(days, asset: asset, today: today)
                for row in quantities { ids.formUnion(row.holdings.coinIDs) }
                let start = capital?.date ?? quantities.first?.day ?? today
                var history = [String: [CoinDay]]()
                var live = [String: CoinPrice]()
                for coin in ids {
                    let closes = FetchDescriptor<StoredCoinDay>(predicate: #Predicate {
                        $0.coinID == coin && $0.day >= start
                    })
                    history[coin] = try context.fetch(closes).compactMap(\.quote)
                    let current = FetchDescriptor<StoredCoinPrice>(predicate: #Predicate { $0.coinID == coin })
                    live[coin] = try context.fetch(current).first?.quote
                }
                let current = try asset.holdings()
                missing = !current.coinIDs.isSubset(of: live.keys) ||
                    missingCloses(quantities, history: history, from: start, until: today)
                performance = .coins(quantities: quantities, prices: history, live: live, flows: flows,
                                     tracksCapital: capital != nil, range: range, today: now)
            } else {
                var values = days.map { ($0.day, $0.value) }
                if let amount = try value(asset, in: context) { values.append((today, amount)) }
                else { missing = true }
                if kind == .typed {
                    flows += postings(asset, since: days.first?.day ?? today)
                } else if asset.isAutomatic {
                    values += try bankDays(before: days.first?.day ?? today, in: context)
                }
                performance = AssetPerformance(values: values, flows: flows, tracksCapital: false,
                                               range: range, today: now, calendar: calendar)
            }
        }
        return AssetHistory(kind: kind, performance: performance, capital: capital,
                            coinIDs: ids, usesPrices: kind == .book || asset.holdingsData != nil, pricesMissing: missing)
    }

    private static func postings(_ asset: StoredAsset, since start: Date) -> [MoneyFlow] {
        let entries = (asset.entries ?? []) + (asset.otherEntries ?? [])
        let applied = entries.compactMap { entry -> (date: Date, amount: Int64, key: String)? in
            guard let row = entry.postingRow, !row.possibleDuplicate,
                  let (date, amount) = row.posting(on: asset.persistentModelID),
                  date >= start, amount != 0 else { return nil }
            return (date, amount, entry.syncID ?? "")
        }.sorted { ($0.date, $0.key) < ($1.date, $1.key) }
        // After the last typed reading the exact pre-withdrawal balance is still recoverable.
        var balance = Int128(asset.amount)
        return applied.map { row in
            let known = asset.updatedAt.map { row.date > $0 && $0 >= start } ?? false
            let before = known ? Int64(clamping: balance) : nil
            if known { balance += Int128(row.amount) }
            return MoneyFlow(date: row.date, amount: row.amount, before: before)
        }
    }

    private static func bankDays(before start: Date, in context: ModelContext) throws -> [(Date, Int64)] {
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.reviewReason == nil && $0.balance != nil && $0.receivedAt < start
        })
        let rows = try context.fetch(query).compactMap(\.postingRow)
        let groups = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.date) }
        return groups.compactMap { day, rows in
            guard let balance = Money.bankBalance(rows) else { return nil }
            return (day, balance.amount)
        }
    }

    private static func missingCloses(_ quantities: [(day: Date, holdings: [Holding])],
                                      history: [String: [CoinDay]], from start: Date, until today: Date) -> Bool {
        let dates = history.mapValues { Set($0.map(\.day)) }
        var end = today
        // The first recorded quantity also covers the days back to the purchase.
        for (index, row) in quantities.enumerated().reversed() where end > start {
            var day = index == 0 ? start : max(start, row.day)
            let ids = row.holdings.coinIDs
            while day < end {
                guard ids.allSatisfy({ dates[$0]?.contains(day) == true }),
                      let next = calendar.date(byAdding: .day, value: 1, to: day) else { return true }
                day = next
            }
            end = row.day
        }
        return false
    }

    private static func coinQuantities(_ days: [StoredAssetDay], asset: StoredAsset, today: Date) throws
        -> [(day: Date, holdings: [Holding])] {
        let decoder = JSONDecoder()
        var result = [(Date, [Holding])]()
        var last: Data?
        for row in days {
            guard let data = row.holdingsData, data != last else { continue }
            last = data
            let holdings = try decoder.decode([Holding].self, from: data)
            if holdings.onlyCoins { result.append((row.day, holdings)) }
        }
        result.append((today, try asset.holdings()))
        return result
    }

    static func refreshPrices(_ id: PersistentIdentifier, in context: ModelContext) async throws {
        let asset = try AssetStore.find(id, in: context)
        guard try kind(asset) == .coins, let key = asset.syncKey else { return }
        let query = FetchDescriptor<StoredAssetDay>(predicate: #Predicate { $0.assetKey == key && $0.holdingsData != nil },
                                                    sortBy: [SortDescriptor(\.day)])
        let quantities = try coinQuantities(context.fetch(query), asset: asset, today: Date())
        let ids = quantities.reduce(into: Set<String>()) { $0.formUnion($1.holdings.coinIDs) }
        await PriceStore.shared.refreshHistory(ids, in: context)
    }
}

private extension Array where Element == Holding {
    var onlyCoins: Bool {
        !isEmpty && allSatisfy {
            if case .coin = $0 { return true }
            return false
        }
    }
}
