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
    var isPurchase: Bool

    init(key: String = UUID().uuidString, assetKey: String, date: Date, amount: Int64,
         before: Int64? = nil, isOpening: Bool = false, isPurchase: Bool = false) {
        self.key = key
        self.assetKey = assetKey
        self.date = date
        self.amount = amount
        self.before = before
        self.isOpening = isOpening
        self.isPurchase = isPurchase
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
    var value: Int64?
    var readAt: Date?
    var holdingsData: Data?

    init(assetKey: String, day: Date, value: Int64?, readAt: Date? = nil, holdingsData: Data? = nil) {
        self.assetKey = assetKey
        self.day = day
        self.value = value
        self.readAt = readAt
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
    let hasMovements: Bool
    let coinIDs: Set<String>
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
        let bank = try AssetStore.bankBalance(in: context)
        for asset in assets where !asset.usesGoldTrades {
            guard let card = byID[asset.id], let key = card.syncKey else { throw AssetError.save }
            let value: Int64?
            let readAt: Date?
            if card.holdingsData != nil {
                // A quantity edit must survive a missing price, even if an earlier quantity was priced today.
                if asset.hasUnpricedHolding && (card.holdingsUpdatedAt == nil || asset.holdings.coinIDs.isEmpty) {
                    continue
                }
                value = asset.hasUnpricedHolding ? nil : asset.amount
                readAt = card.holdingsUpdatedAt
            } else if card.isAutomatic, let bank, bank.date >= (card.updatedAt ?? .distantPast) {
                value = bank.amount
                readAt = bank.date
            } else {
                guard asset.updatedAt != nil else { continue }
                value = card.amount
                readAt = card.updatedAt
            }
            if let row = rows[key] {
                if row.value != value { row.value = value }
                if row.readAt != readAt { row.readAt = readAt }
                if row.holdingsData != card.holdingsData { row.holdingsData = card.holdingsData }
            } else {
                context.insert(StoredAssetDay(assetKey: key, day: day, value: value, readAt: readAt,
                                              holdingsData: card.holdingsData))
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

    static func stage(_ amount: Int64, for asset: StoredAsset, at date: Date, newAmount: Int64,
                      in context: ModelContext) throws {
        guard let key = asset.syncKey, asset.role == nil, !asset.usesGoldTrades, amount != 0,
              (-Portfolio.maximumAmount...Portfolio.maximumAmount).contains(amount),
              let before = try value(asset, in: context), newAmount - before == amount else {
            throw AssetError.invalidAmount
        }
        context.insert(StoredAssetFlow(assetKey: key, date: date, amount: amount, before: before))
    }

    static func stageHoldings(_ holdings: [Holding], replacing previous: [Holding], on asset: StoredAsset,
                              payment: Int64?, at now: Date, in context: ModelContext) throws {
        guard let key = asset.syncKey else { throw AssetError.missing }
        let today = calendar.startOfDay(for: now)
        let capital = try opening(key, in: context)
        let past = FetchDescriptor<StoredAssetDay>(predicate: #Predicate { $0.assetKey == key && $0.day < today })
        let preserve = previous.onlyCoins && (capital?.date ?? today) < today
        let first = previous.coinIDs.isEmpty && holdings.onlyCoins && capital == nil && (payment ?? 0) > 0
        let days = (preserve || first) ? try context.fetch(past) : []
        let priorCoins = try days.contains { row in
            guard first, let data = row.holdingsData else { return false }
            return try JSONDecoder().decode([Holding].self, from: data).onlyCoins
        }
        let before = try value(asset, in: context)
        if previous.onlyCoins && holdings.coinIDs.isEmpty && before == nil && (payment ?? 0) >= 0 {
            throw AssetError.missingPrice
        }
        if let payment {
            guard asset.role == nil, payment != 0, (-Portfolio.maximumAmount...Portfolio.maximumAmount).contains(payment),
                  !holdings.isEmpty || payment < 0 else { throw AssetError.invalidAmount }
            if first && !priorCoins {
                context.insert(StoredAssetFlow(key: StoredAssetFlow.openingKey(key), assetKey: key,
                                               date: now, amount: payment, isOpening: true, isPurchase: true))
            } else {
                let execution = holdings.isEmpty ? -payment : before
                context.insert(StoredAssetFlow(assetKey: key, date: now, amount: payment, before: execution))
            }
        }
        if preserve && days.isEmpty, let yesterday = calendar.date(byAdding: .day, value: -1, to: today) {
            context.insert(StoredAssetDay(assetKey: key, day: yesterday, value: before,
                                          readAt: asset.holdingsUpdatedAt, holdingsData: asset.holdingsData))
        }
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
        let existing = try opening(key, in: context)
        let start: Date
        let purchase: Bool
        switch try kind(asset) {
        case .balance, .book: throw EntryError.unavailable
        case .typed:
            start = now
            purchase = false
        case .coins:
            guard let date, calendar.startOfDay(for: date) <= now else { throw EntryError.invalidDate }
            let day = calendar.startOfDay(for: date)
            if let existing, calendar.isDate(existing.date, inSameDayAs: day) {
                start = existing.date
            } else {
                start = day
            }
            purchase = existing?.isPurchase ?? (asset.updatedAt == nil)
        }
        try AfterSave.begin(in: context)
        if let existing {
            existing.date = start
            existing.amount = amount
            existing.isPurchase = purchase
        } else {
            context.insert(StoredAssetFlow(key: StoredAssetFlow.openingKey(key), assetKey: key,
                                           date: start, amount: amount, isOpening: true, isPurchase: purchase))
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
        var hasMovements = false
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
            var bases = [(Date, Int64, Date?)]()
            var values = [(day: Date, value: Int64)]()
            var quantities = [(day: Date, holdings: [Holding])]()
            let decoder = JSONDecoder()
            for row in days {
                if let data = row.holdingsData {
                    let held = try decoder.decode([Holding].self, from: data)
                    if kind == .coins && held.onlyCoins {
                        quantities.append((row.day, held))
                        continue
                    }
                    if let value = row.value { values.append((row.day, value)) }
                    else { missing = true }
                } else {
                    guard let value = row.value else { throw AssetError.save }
                    bases.append((row.day, value, row.readAt))
                }
                if kind == .coins && !quantities.isEmpty { quantities.append((row.day, [])) }
            }
            if kind == .coins {
                quantities.append((today, try asset.holdings()))
            } else if asset.holdingsData != nil || asset.isAutomatic {
                if let amount = try value(asset, in: context) { values.append((today, amount)) }
                else { missing = true }
            }
            // The last typed base still prices postings made before a switch to coins today.
            if !asset.isAutomatic { bases.append((today, asset.amount, asset.updatedAt)) }
            let replay = AssetPerformance.replay(readings: bases, postings: postings(asset))
            values += replay.values.filter { $0.day < today || asset.holdingsData == nil }
            var flows = [MoneyFlow]()
            if kind != .balance {
                let request = FetchDescriptor<StoredAssetFlow>(predicate: #Predicate { $0.assetKey == key },
                                                               sortBy: [SortDescriptor(\.date), SortDescriptor(\.key)])
                for row in try context.fetch(request) {
                    let flow = MoneyFlow(date: row.date, amount: row.amount, before: row.before,
                                         isOpening: row.isOpening, isPurchase: row.isPurchase)
                    if row.isOpening {
                        guard capital == nil else { throw AssetError.save }
                        capital = flow
                    } else { flows.append(flow) }
                }
                let from = min(days.first?.day ?? today, capital?.date ?? today)
                flows += replay.flows.filter { $0.date >= from }
                // Earlier movements still explain changes on typed days, before tracking starts.
                if let capital, capital.isPurchase, !days.contains(where: { $0.day < capital.date && $0.holdingsData == nil }) {
                    flows.removeAll { $0.date < capital.date }
                }
                let start = capital?.date ?? .distantPast
                hasMovements = flows.contains { $0.date >= start }
                if let capital { flows.insert(capital, at: 0) }
            }
            if kind == .coins {
                for row in quantities { ids.formUnion(row.holdings.coinIDs) }
                let first = quantities.first?.day ?? today
                let start = capital?.isPurchase == true && values.isEmpty
                    ? calendar.startOfDay(for: capital?.date ?? first) : first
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
                let current = quantities.last?.holdings.coinIDs ?? []
                missing = missing || !current.isSubset(of: live.keys) ||
                    missingCloses(quantities, history: history, from: start, until: today)
                performance = .coins(quantities: quantities, prices: history, live: live, flows: flows,
                                     tracksCapital: false, typed: values, range: range, today: now)
            } else {
                if asset.isAutomatic {
                    values += try bankDays(before: days.first?.day ?? today, in: context)
                }
                performance = AssetPerformance(values: values, flows: flows, tracksCapital: false,
                                               range: range, today: now, calendar: calendar)
            }
        }
        return AssetHistory(kind: kind, performance: performance, capital: capital, hasMovements: hasMovements,
                            coinIDs: ids, usesPrices: kind == .book || asset.holdingsData != nil, pricesMissing: missing)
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

    private static func bankDays(before start: Date, in context: ModelContext) throws -> [(Date, Int64)] {
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.reviewReason == nil && $0.balance != nil && $0.receivedAt < start
        })
        let rows = try context.fetch(query).compactMap(\.postingRow)
        return Money.bankDays(rows, calendar: calendar).map { ($0.date, $0.amount) }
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
}

private extension Array where Element == Holding {
    var onlyCoins: Bool {
        !isEmpty && allSatisfy {
            if case .coin = $0 { return true }
            return false
        }
    }
}
