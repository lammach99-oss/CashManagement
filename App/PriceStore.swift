import CashCore
import Foundation
import Observation
import SwiftData

struct HoldingValue {
    let amount: Int64?
    let priceDate: Date?
    let goldKind: GoldKind?
    let missingCoins: [String]
}

extension Array where Element == Holding {
    var coinIDs: Set<String> {
        Set(compactMap { holding in
            guard case .coin(let id, _) = holding else { return nil }
            return id
        })
    }
}

@Model
final class StoredGoldDay {
    var code: String
    var day: Date
    var buy: Int64
    var sell: Int64

    init(kind: GoldKind, quote: GoldDay) {
        code = kind.rawValue
        day = quote.day
        buy = quote.buy
        sell = quote.sell
    }

    var quote: GoldDay { GoldDay(day: day, buy: buy, sell: sell) }
}

@Model
final class StoredCoinPrice {
    var coinID: String
    // Keep every decimal digit even when the backing SQLite store uses floating point.
    var vnd: String
    var date: Date

    init(id: String, quote: CoinPrice) {
        coinID = id
        vnd = quote.vnd.description
        date = quote.date
    }

    var quote: CoinPrice? {
        guard let value = Decimal(string: vnd, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        return CoinPrice(vnd: value, date: date)
    }
}

@MainActor @Observable final class PriceStore {
    static let shared = PriceStore()
    private(set) var isRefreshing = false
    private(set) var lastError: String?

    private(set) var historyLoading = Set<String>()
    private(set) var historyErrors = [String: String]()
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    private static let limited = "Nguồn giá đang giới hạn lượt gọi. Hãy thử lại sau vài phút."

    private let successKey = "Prices.lastSuccess"
    private let coveredKey = "Prices.coveredCoinIDs"
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var pending: Bool?
    @ObservationIgnored private var pendingCoins = Set<String>()
    @ObservationIgnored private var failure: (date: Date, limited: Bool, repeated: Bool)?
    @ObservationIgnored private var historyLimited: Date?
    @ObservationIgnored private var historyFailures = [String: Date]()
    @ObservationIgnored private var lastDay: Date
    private let defaults: UserDefaults
    private let now: () -> Date
    private let loadContext: @MainActor () throws -> ModelContext

    private init() {
        defaults = .standard
        now = { Date() }
        loadContext = { try NoticeStore.container().mainContext }
        lastDay = Prices.calendar.startOfDay(for: Date())
    }

    #if DEBUG
    @ObservationIgnored private var source: (@MainActor (Set<String>) async -> (PriceFeed, PriceFeed, PriceFeed))?
    @ObservationIgnored var historySource: (@MainActor (String) -> PriceFeed)?

    init(context: ModelContext, defaults: UserDefaults, now: @escaping () -> Date,
         source: @escaping @MainActor (Set<String>) async -> (PriceFeed, PriceFeed, PriceFeed)) {
        loadContext = { context }
        lastDay = Prices.calendar.startOfDay(for: now())
        self.defaults = defaults
        self.now = now
        self.source = source
    }
    #endif

    func goldHistory(_ kind: GoldKind, in context: ModelContext) throws -> [GoldDay] {
        let code = kind.rawValue
        let request = FetchDescriptor<StoredGoldDay>(predicate: #Predicate { $0.code == code },
                                                     sortBy: [SortDescriptor(\.day)])
        return try context.fetch(request).map(\.quote)
    }

    func latestGold(in context: ModelContext) throws -> [GoldKind: GoldDay] {
        var gold = [GoldKind: GoldDay]()
        for kind in GoldKind.allCases {
            let code = kind.rawValue
            var request = FetchDescriptor<StoredGoldDay>(predicate: #Predicate { $0.code == code },
                                                         sortBy: [SortDescriptor(\.day, order: .reverse)])
            request.fetchLimit = 1
            gold[kind] = try context.fetch(request).first?.quote
        }
        return gold
    }

    func coinPrices(in context: ModelContext) throws -> [String: CoinPrice] {
        var coins = [String: CoinPrice]()
        for row in try context.fetch(FetchDescriptor<StoredCoinPrice>()) { coins[row.coinID] = row.quote }
        return coins
    }

    func value(of holdings: [Holding], in context: ModelContext) throws -> HoldingValue {
        var gold = [GoldKind: GoldDay]()
        let hasGold = holdings.contains { holding in
            if case .gold = holding { return true }
            return false
        }
        if hasGold { gold = try latestGold(in: context) }
        let coins: [String: CoinPrice] = holdings.coinIDs.isEmpty ? [:] : try coinPrices(in: context)
        let result = Prices.value(of: holdings, gold: gold, coins: coins, now: Date())
        return HoldingValue(amount: result.amount, priceDate: result.priceDate,
                            goldKind: result.goldKind, missingCoins: result.missingCoins)
    }

    func refresh(force: Bool, extraCoinIDs: Set<String> = []) async {
        await requestRefresh(force: force, extraCoinIDs: extraCoinIDs)?.value
    }

    @discardableResult
    func requestRefresh(force: Bool, extraCoinIDs: Set<String> = []) -> Task<Void, Never>? {
        #if DEBUG
        if DemoScreen.current != nil && source == nil { return nil }
        #endif
        // A merge during a fetch needs a fresh look at holdings. Never downgrade a queued force.
        pending = force || pending == true
        pendingCoins.formUnion(extraCoinIDs)
        if let refreshTask { return refreshTask }
        let task = Task { @MainActor in await runRefresh() }
        refreshTask = task
        return task
    }

    private func runRefresh() async {
        var forced = false
        while let force = pending, canRefresh {
            var limited = false
            do {
                let context = try loadContext()
                guard !context.hasChanges else { break }
                let extra = pendingCoins
                pending = nil
                pendingCoins.removeAll()
                let ids = try requestedCoinIDs(extraCoinIDs: extra, in: context)
                let covered = Set(defaults.stringArray(forKey: coveredKey) ?? [])
                let stored: Set<String> = ids.isEmpty ? [] : try Set(coinPrices(in: context).keys)
                let success = defaults.object(forKey: successKey) as? Date
                let started = now()
                guard Prices.refreshDue(now: started, lastSuccess: success, requested: ids, covered: covered,
                                        stored: stored, failure: failure, force: force) else { continue }
                isRefreshing = true
                let responses = await replies(for: ids)
                guard canRefresh, !context.hasChanges else {
                    pending = force || pending == true
                    pendingCoins.formUnion(extra)
                    break
                }
                limited = [responses.0, responses.1, responses.2].contains(.limited)
                try savePrices(responses, ids: ids, started: started, limited: limited, in: context)
                forced = forced || force
            } catch {
                failure = (now(), limited, failure != nil)
                lastError = "Không lưu được giá trên máy."
                break
            }
        }
        refreshTask = nil
        if isRefreshing { isRefreshing = false }
        if forced && canRefresh && !BackupEnvironment.demo && DeviceSync.shared.isOn {
            await SheetSync.shared.sync()
        }
    }

    private var canRefresh: Bool {
        !AppLock.shared.isLocked && !BackupStore.shared.isWorking && BackupStore.shared.writeError == nil
    }

    func requestedCoinIDs(extraCoinIDs: Set<String>, in context: ModelContext) throws -> Set<String> {
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        let held = try assets.flatMap { try $0.holdings() }.coinIDs
        return held.union(extraCoinIDs).intersection(Coins.all.map(\.id))
    }

    private static func client() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 15
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }

    private func historyPaused(_ id: String, at date: Date) -> Bool {
        if let historyLimited, (0..<300).contains(date.timeIntervalSince(historyLimited)) { return true }
        guard let failed = historyFailures[id] else { return false }
        return (0..<60).contains(date.timeIntervalSince(failed))
    }

    /// When an open chart should ask again by itself; nil when nothing it needs has failed.
    func historyRetry(_ ids: Set<String>) -> Date? {
        let date = now()
        let failures = ids.compactMap { historyFailures[$0] } + [historyLimited].compactMap { $0 }
        return failures.map { $0.addingTimeInterval(300) }.filter { $0 > date }.max()
    }

    func refreshHistory(_ ids: Set<String>, force: Bool = false, in context: ModelContext) async {
        #if DEBUG
        if DemoScreen.current != nil && historySource == nil { return }
        #endif
        let requested = ids.intersection(Coins.all.map(\.id))
        let date = now()
        let completed = CoinHistory.lastCompleted(at: date)
        let pending = requested.subtracting(historyLoading).filter { id in
            if force { return true }
            guard !historyPaused(id, at: date) else { return false }
            let last = defaults.object(forKey: "CoinHistory.close." + id) as? Date
            return last != completed
        }
        let previous = historyTask
        guard !pending.isEmpty else {
            if !requested.isDisjoint(with: historyLoading) { await previous?.value }
            return
        }
        historyLoading.formUnion(pending)
        // A second card may open while the first is waiting for a response.
        let task = Task { @MainActor in
            await previous?.value
            let client = Self.client()
            defer { client.finishTasksAndInvalidate() }
            let previousLimit = historyLimited
            var remaining = pending.sorted()[...]
            while let id = remaining.first {
                // A spot request can hit the limit while a chart is loading.
                guard historyLimited == previousLimit, force || !historyPaused(id, at: self.now()) else { break }
                remaining = remaining.dropFirst()
                defer { historyLoading.remove(id) }
                historyErrors[id] = nil
                let response = await historyReply(id, using: client)
                let now = self.now()
                if response == .limited {
                    historyLimited = now
                    historyErrors[id] = Self.limited
                    break
                }
                guard !BackupStore.shared.restorePending else { continue }
                guard case .json(let data) = response,
                      let days = try? CoinHistory.days(data, through: now), let last = days.last else {
                    historyFailures[id] = now
                    historyErrors[id] = "Không tải được lịch sử giá. Hãy thử lại sau."
                    continue
                }
                do {
                    try saveHistory(days, id: id, in: context)
                    historyFailures[id] = nil
                    defaults.set(last.day, forKey: "CoinHistory.close." + id)
                } catch {
                    historyFailures[id] = now
                    historyErrors[id] = "Không lưu được giá trên máy."
                }
            }
            if !remaining.isEmpty { historyLoading.subtract(remaining) }
            if historyLoading.isEmpty { historyTask = nil }
        }
        historyTask = task
        await task.value
    }

    private func historyReply(_ id: String, using client: URLSession) async -> PriceFeed {
        #if DEBUG
        if let historySource { return historySource(id) }
        #endif
        return await PriceFeed.history(id, using: client)
    }

    private func saveHistory(_ days: [CoinDay], id: String, in context: ModelContext) throws {
        guard !context.hasChanges, let first = days.first?.day else { throw AssetError.save }
        let query = FetchDescriptor<StoredCoinDay>(predicate: #Predicate { $0.coinID == id && $0.day >= first })
        let existing = try context.fetch(query)
        let stored = Dictionary(uniqueKeysWithValues: existing.map { ($0.day, $0) })
        for quote in days {
            if let row = stored[quote.day] {
                if row.vnd != quote.vnd.description { row.vnd = quote.vnd.description }
            } else {
                context.insert(StoredCoinDay(id: id, quote: quote))
            }
        }
        if context.hasChanges { try AfterSave.saveOnly(context) }
    }

    private func replies(for ids: Set<String>) async -> (PriceFeed, PriceFeed, PriceFeed) {
        #if DEBUG
        if let source { return await source(ids) }
        #endif
        let client = Self.client()
        defer { client.finishTasksAndInvalidate() }
        async let sjc = PriceFeed.gold(.sjc, using: client)
        async let ring = PriceFeed.gold(.ring, using: client)
        async let coins = PriceFeed.coins(ids, using: client)
        return await (sjc, ring, coins)
    }

    private func savePrices(_ replies: (PriceFeed, PriceFeed, PriceFeed), ids: Set<String>,
                            started: Date, limited: Bool, in context: ModelContext) throws {
        let (sjcReply, ringReply, coinReply) = replies
        let now = self.now()
        if coinReply == .limited { historyLimited = now }
        let gold: [GoldKind: PriceFeed] = [.sjc: sjcReply, .ring: ringReply]
        var failed = false
        do {
            for (kind, response) in gold {
                guard case .json(let data) = response,
                      let days = try? Prices.goldDays(data, kind: kind, through: now), !days.isEmpty else {
                    failed = true
                    continue
                }
                try upsert(days, kind: kind, in: context)
            }
            if !ids.isEmpty {
                if case .json(let data) = coinReply,
                   let quotes = try? Prices.coinPrices(data, ids: ids, through: now) {
                    if quotes.count != ids.count { failed = true }
                    try upsert(quotes, in: context)
                } else {
                    failed = true
                }
            }
            // The SJC fallback can change at Vietnamese midnight even with unchanged quotes.
            let day = Prices.calendar.startOfDay(for: now)
            if context.hasChanges || lastDay != day {
                try AfterSave.commit(in: context, failure: nil)
            }
            lastDay = day
        } catch {
            context.rollback()
            throw error
        }
        if limited || failed {
            failure = (now, limited, failure != nil)
            lastError = limited ? Self.limited : "Không tải được đầy đủ giá. Hãy thử lại sau."
        } else {
            lastError = nil
            failure = nil
            defaults.set(ids.sorted(), forKey: coveredKey)
            defaults.set(started, forKey: successKey)
        }
    }

    private func upsert(_ days: [GoldDay], kind: GoldKind, in context: ModelContext) throws {
        guard let first = days.first?.day else { return }
        let code = kind.rawValue
        let request = FetchDescriptor<StoredGoldDay>(predicate: #Predicate { $0.code == code && $0.day >= first })
        let stored = try context.fetch(request)
        for quote in days {
            if let row = stored.first(where: { $0.day == quote.day }) {
                if row.buy != quote.buy { row.buy = quote.buy }
                if row.sell != quote.sell { row.sell = quote.sell }
            } else {
                context.insert(StoredGoldDay(kind: kind, quote: quote))
            }
        }
    }

    private func upsert(_ quotes: [String: CoinPrice], in context: ModelContext) throws {
        let stored = try context.fetch(FetchDescriptor<StoredCoinPrice>())
        for (id, quote) in quotes {
            if let row = stored.first(where: { $0.coinID == id }) {
                guard quote.date >= row.date, quote != row.quote else { continue }
                row.vnd = quote.vnd.description
                row.date = quote.date
            } else {
                context.insert(StoredCoinPrice(id: id, quote: quote))
            }
        }
    }
}

enum PriceFeed: Equatable {
    case json(Data), limited, failed, skipped

    static func gold(_ kind: GoldKind, using session: URLSession) async -> PriceFeed {
        await get("https://www.vang.today/api/prices?type=\(kind.rawValue)&days=30", using: session)
    }

    static func coins(_ ids: Set<String>, using session: URLSession) async -> PriceFeed {
        guard !ids.isEmpty else { return .skipped }
        let codes = ids.sorted().joined(separator: ",")
        return await get("https://api.coingecko.com/api/v3/simple/price?ids=\(codes)"
                         + "&vs_currencies=vnd&include_last_updated_at=true&precision=full", using: session)
    }

    static func history(_ id: String, using session: URLSession) async -> PriceFeed {
        await get("https://api.coingecko.com/api/v3/coins/\(id)/market_chart?vs_currency=vnd&days=365&interval=daily",
                  using: session)
    }

    private static func get(_ address: String, using session: URLSession) async -> PriceFeed {
        guard let url = URL(string: address),
              let (data, response) = try? await session.data(for: URLRequest(url: url), delegate: PriceRedirect()),
              let http = response as? HTTPURLResponse else { return .failed }
        if http.statusCode == 429 { return .limited }
        guard http.statusCode == 200, http.mimeType?.lowercased() == "application/json" else { return .failed }
        return .json(data)
    }
}

private final class PriceRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, url.scheme == "https", url.host == task.originalRequest?.url?.host,
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return request
    }
}
