import CashCore
import Foundation
import SwiftData

@Model
final class StoredCapital {
    @Attribute(.unique) var key: String
    var assetKey: String
    var date: Date
    var amount: Int64
    var balance: Int64?

    init(key: String, assetKey: String, date: Date, amount: Int64, balance: Int64? = nil) {
        self.balance = balance
        self.key = key
        self.assetKey = assetKey
        self.date = date
        self.amount = amount
    }

    @MainActor static func openingKey(_ assetKey: String) -> String {
        EntryStore.stableID("asset-opening:" + assetKey)
    }
}

@Model
final class StoredAssetChange {
    @Attribute(.unique) var key: String
    var assetKey: String
    var date: Date
    var amount: Int64?
    var holdingsData: Data?
    var moved: Int64
    var before: Int64?
    var saleData: Data?

    init(key: String = UUID().uuidString, assetKey: String, date: Date, amount: Int64?,
         holdingsData: Data? = nil, moved: Int64 = 0, before: Int64? = nil, saleData: Data? = nil) {
        self.key = key
        self.assetKey = assetKey
        self.date = date
        self.amount = amount
        self.holdingsData = holdingsData
        self.moved = moved
        self.before = before
        self.saleData = saleData
    }

    func change() throws -> AssetChange {
        let state: AssetChange.State
        if let amount, holdingsData == nil, amount >= 0 {
            state = .typed(amount)
        } else if let holdingsData, amount == nil {
            let holdings = try JSONDecoder().decode([Holding].self, from: holdingsData)
            guard !holdings.isEmpty else { throw AssetError.invalidHoldings }
            state = .holdings(holdings)
        } else { throw AssetError.invalidAmount }
        let sale = try saleData.map { try JSONDecoder().decode(AssetChange.Sale.self, from: $0) }
        if let sale, !sale.isValid || moved >= 0 { throw AssetError.invalidAmount }
        return AssetChange(date: date, state: state, moved: moved, before: before, sale: sale)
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
    let hasMovements: Bool
    let coinIDs: Set<String>
    fileprivate let usesPrices: Bool
    let pricesMissing: Bool

    @MainActor var pricesLoading: Bool {
        usesPrices && (PriceStore.shared.isRefreshing || !PriceStore.shared.historyLoading.isDisjoint(with: coinIDs))
    }

    @MainActor var priceError: String? {
        guard pricesMissing else { return nil }
        let error = performance.missingCoins.sorted().compactMap { PriceStore.shared.historyErrors[$0] }.first
        return error ?? (performance.summary.value == nil ? PriceStore.shared.lastError : nil)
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

    static func record(now: Date, in context: ModelContext) throws {
        for card in try context.fetch(FetchDescriptor<StoredAsset>()) where !card.usesGoldTrades {
            try record(card, now: now, in: context)
        }
    }

    private static func record(_ card: StoredAsset, now: Date, in context: ModelContext) throws {
        guard let key = card.syncKey else { throw AssetError.save }
        let date = card.holdingsData == nil ? card.updatedAt : now
        guard let date else { return }
        // A row written while the clock was ahead must not hide the current state.
        var query = FetchDescriptor<StoredAssetChange>(predicate: #Predicate { $0.assetKey == key && $0.date <= date },
            sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.key, order: .reverse)])
        query.fetchLimit = 1
        let latest = try context.fetch(query).first
        if let data = card.holdingsData {
            if latest?.holdingsData == data { return }
            if let latest, try latest.change().state == .holdings(card.holdings()) { return }
        } else if let latest, latest.date == date {
            if latest.amount == card.amount { return }
            let existing = FetchDescriptor<StoredAssetChange>(predicate: #Predicate {
                $0.assetKey == key && $0.date == date
            })
            if try context.fetch(existing).contains(where: { $0.amount == card.amount }) { return }
        }
        var before: Int64?
        if let latest, !card.isAutomatic {
            if let amount = latest.amount {
                before = WalletBalance(typed: amount, updatedAt: latest.date,
                                       entries: entries(card, through: date)).amount
            } else if card.holdingsData != nil {
                before = try PriceStore.shared.value(of: latest.change().state.holdings, in: context).amount
            }
        }
        context.insert(StoredAssetChange(key: try nextKey(key, at: date, in: context), assetKey: key, date: date,
                                         amount: card.holdingsData == nil ? card.amount : nil,
                                         holdingsData: card.holdingsData, before: before))
    }

    // Corrections of one picture share its time, so the key keeps their order on every device.
    private static func nextKey(_ asset: String, at date: Date, in context: ModelContext) throws -> String {
        let count = try context.fetchCount(FetchDescriptor<StoredAssetChange>(predicate: #Predicate {
            $0.assetKey == asset && $0.date == date
        }))
        return String(format: "%08X", count) + UUID().uuidString.dropFirst(8)
    }

    // The merge keeps one device's balance but every row of the log. The newest row is the balance to show.
    static func adoptLatest(_ card: StoredAsset, incoming: Set<SyncKey>, now: Date, in context: ModelContext) throws {
        guard !card.usesGoldTrades, card.holdingsData == nil, let key = card.syncKey, let date = card.updatedAt
        else { return }
        var query = FetchDescriptor<StoredAssetChange>(predicate: #Predicate {
            $0.assetKey == key && $0.date > date && $0.date <= now
        }, sortBy: [SortDescriptor(\.date, order: .reverse), SortDescriptor(\.key, order: .reverse)])
        query.fetchLimit = 1
        guard let row = try context.fetch(query).first,
              incoming.contains(SyncKey(kind: .assetChange, id: row.key)) || incoming.contains(SyncKey(kind: .asset, id: key)),
              row.holdingsData == nil || card.role == nil else { return }
        if let amount = row.amount { card.amount = amount }
        card.holdingsData = row.holdingsData
        card.updatedAt = row.date
    }

    static func deleteHistory(of asset: StoredAsset, in context: ModelContext) throws {
        guard let key = asset.syncKey else { throw AssetError.save }
        if let row = try opening(key, in: context) { context.delete(row) }
        let query = FetchDescriptor<StoredAssetChange>(predicate: #Predicate { $0.assetKey == key })
        for row in try context.fetch(query) { context.delete(row) }
    }

    static func stage(_ asset: StoredAsset, at date: Date, amount: Int64?, holdings: [Holding] = [],
                      data: Data? = nil, payment: Int64?, in context: ModelContext) throws {
        guard let key = asset.syncKey else { throw AssetError.missing }
        let previous = try asset.holdings()
        let before: Int64?
        if previous.isEmpty {
            before = try balance(asset, at: date, in: context)
        } else {
            before = try PriceStore.shared.value(of: previous, in: context).amount
        }
        var sale: AssetChange.Sale?
        try record(asset, now: Date(timeIntervalSinceReferenceDate: date.timeIntervalSinceReferenceDate.nextDown), in: context)
        if let payment {
            guard asset.role == nil, payment != 0, (-Portfolio.maximumAmount...Portfolio.maximumAmount).contains(payment)
            else { throw AssetError.invalidAmount }
            if let amount, !previous.onlyCoins || payment >= 0 || amount != 0 {
                guard let before, amount - before == payment else { throw AssetError.invalidAmount }
            } else if payment < 0 {
                let prices = try PriceStore.shared.coinPrices(in: context)
                sale = AssetChange.Sale(from: previous, to: holdings, prices: prices)
                guard sale != nil else { throw AssetError.missingSalePrices }
            } else if holdings.onlyCoins, previous.coinIDs.isEmpty, try opening(key, in: context) == nil {
                let query = FetchDescriptor<StoredAssetChange>(predicate: #Predicate { $0.assetKey == key && $0.holdingsData != nil })
                let changes = try context.fetch(query).map { try $0.change() }
                if !AssetChange.hasHeldCoins(changes) {
                    context.insert(StoredCapital(key: StoredCapital.openingKey(key), assetKey: key, date: date, amount: payment))
                }
            }
        }
        // A picture taken before the capital was typed changes the balance that capital was typed on.
        if let amount, let row = try opening(key, in: context), row.balance != nil, row.date > date {
            row.balance = WalletBalance(typed: amount, updatedAt: date, entries: entries(asset, through: row.date)).amount
        }
        let encoded = try sale.map { try JSONEncoder().encode($0) }
        context.insert(StoredAssetChange(key: try nextKey(key, at: date, in: context), assetKey: key, date: date, amount: amount, holdingsData: data,
                                         moved: payment ?? 0, before: before, saleData: encoded))
    }

    static func balance(_ asset: StoredAsset, at date: Date, in context: ModelContext) throws -> Int64? {
        let bank = asset.isAutomatic ? try AssetStore.bankBalance(in: context) : nil
        let wallet = WalletBalance(typed: asset.amount, updatedAt: asset.updatedAt, bank: bank,
                                   entries: entries(asset, through: date))
        return wallet.updatedAt == nil ? nil : wallet.amount
    }

    private static func entries(_ asset: StoredAsset, through date: Date) -> [(Date, Int64)] {
        postings(asset).filter { $0.date <= date }.map { ($0.date, $0.amount) }
    }

    private static func opening(_ key: String, in context: ModelContext) throws -> StoredCapital? {
        let query = FetchDescriptor<StoredCapital>(predicate: #Predicate { $0.assetKey == key })
        let rows = try context.fetch(query)
        guard rows.count <= 1 else { throw AssetError.save }
        return rows.first
    }

    static func setCapital(_ amount: Int64, date: Date? = nil, for id: PersistentIdentifier,
                           in context: ModelContext) throws {
        let asset = try AssetStore.find(id, in: context)
        guard let key = asset.syncKey, (1...Portfolio.maximumAmount).contains(amount) else { throw AssetError.invalidAmount }
        let now = Date()
        let existing = try opening(key, in: context)
        let start: Date
        switch try kind(asset) {
        case .balance, .book: throw EntryError.unavailable
        case .typed:
            start = now
        case .coins:
            guard let date, calendar.startOfDay(for: date) <= now else { throw EntryError.invalidDate }
            let day = calendar.startOfDay(for: date)
            if let existing, calendar.isDate(existing.date, inSameDayAs: day) {
                start = existing.date
            } else {
                // The amount paid on that day is the first purchase, so its own row must not add it again.
                let query = FetchDescriptor<StoredAssetChange>(predicate: #Predicate { $0.assetKey == key },
                                                               sortBy: [SortDescriptor(\.date)])
                let purchase = try context.fetch(query).first { try AssetChange.hasHeldCoins([$0.change()]) }
                if let purchase, purchase.moved > 0, calendar.isDate(purchase.date, inSameDayAs: day) {
                    start = purchase.date
                } else {
                    start = day
                }
            }
        }
        let balance = try kind(asset) == .typed ? Self.balance(asset, at: now, in: context) : nil
        try AfterSave.begin(in: context)
        if let existing {
            existing.balance = balance
            existing.date = start
            existing.amount = amount
        } else {
            context.insert(StoredCapital(key: StoredCapital.openingKey(key), assetKey: key,
                                         date: start, amount: amount, balance: balance))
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
        let now = Date()
        let prices = PriceStore.shared
        let query = FetchDescriptor<StoredAssetChange>(predicate: #Predicate { $0.assetKey == key && $0.date <= now },
                                                       sortBy: [SortDescriptor(\.date), SortDescriptor(\.key)])
        let changes: [AssetChange] = kind == .book ? [] : try context.fetch(query).map { try $0.change() }
        let items = changes.flatMap { $0.state.holdings }
        var gold = [GoldKind: [GoldDay]]()
        if kind == .book || items.contains(where: { if case .gold = $0 { return true }; return false }) {
            for code in GoldKind.allCases { gold[code] = try prices.goldHistory(code, in: context) }
        }
        if kind == .book {
            let book = try AssetPerformance.gold(trades: GoldTradeStore.trades(in: context), prices: gold,
                                                 range: range, today: now)
            return AssetHistory(kind: kind, performance: book, capital: nil, hasMovements: false,
                                coinIDs: [], usesPrices: true, pricesMissing: book.summary.profit == nil)
        }
        var capital: MoneyFlow?
        var openingBalance: Int64?
        if kind != .balance, let row = try opening(key, in: context) {
            capital = MoneyFlow(date: row.date, amount: row.amount)
            openingBalance = row.balance
        }
        let ids = items.coinIDs
        var history = [String: [CoinDay]]()
        for coin in ids {
            let closes = FetchDescriptor<StoredCoinDay>(predicate: #Predicate { $0.coinID == coin })
            history[coin] = try context.fetch(closes).compactMap(\.quote)
        }
        let live: [String: CoinPrice] = ids.isEmpty ? [:] : try prices.coinPrices(in: context)
        let entries = postings(asset)
        let bank: [BalanceReading] = asset.isAutomatic ? try Money.bankReadings(AssetStore.bankRows(in: context)) : []
        let series = AssetPerformance(changes: changes, postings: entries, opening: capital, openingBalance: openingBalance, bank: bank,
                                      prices: history, live: live, gold: gold, range: range, today: now)
        let start = capital?.date ?? .distantPast
        let moved = changes.contains { $0.moved != 0 && $0.date > start } || entries.contains { $0.date > start }
        let missing = !series.missingCoins.isEmpty || (asset.holdingsData != nil && series.summary.value == nil)
        return AssetHistory(kind: kind, performance: series, capital: capital, hasMovements: moved,
                            coinIDs: ids, usesPrices: !items.isEmpty, pricesMissing: missing)
    }

    private static func postings(_ asset: StoredAsset) -> [MoneyFlow] {
        let entries = (asset.entries ?? []) + (asset.otherEntries ?? [])
        return entries.sorted { ($0.syncID ?? "") < ($1.syncID ?? "") }.compactMap { entry in
            guard let row = entry.postingRow, !row.possibleDuplicate,
                  let (date, amount) = row.posting(on: asset.persistentModelID), amount != 0 else { return nil }
            let effective = WalletBalance.postingDate(date, coveredAt: asset.isAutomatic ? row.coveredAt : nil)
            return MoneyFlow(date: effective, amount: amount)
        }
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
