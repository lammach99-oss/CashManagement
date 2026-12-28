import CashCore
import Foundation
import SwiftData

@Model
final class StoredGoldTrade {
    var syncID: String
    var entryOrder: Int
    var isBuy: Bool
    var code: String
    var quantity: String // Preserve Decimal precision in SQLite, as for StoredCoinPrice.
    var pricePerChi: Int64
    var date: Date
    var note: String

    init(_ trade: GoldTrade) {
        syncID = trade.id
        entryOrder = trade.order
        isBuy = trade.isBuy
        code = trade.kind.rawValue
        quantity = trade.chi.description
        pricePerChi = trade.pricePerChi
        date = trade.date
        note = trade.note
    }

    func trade() throws -> GoldTrade {
        guard let kind = GoldKind(rawValue: code),
              let chi = Decimal(string: quantity, locale: Locale(identifier: "en_US_POSIX")) else {
            throw GoldTradeError.invalid
        }
        return GoldTrade(id: syncID, isBuy: isBuy, kind: kind, chi: chi, pricePerChi: pricePerChi,
                         date: date, order: entryOrder, note: note)
    }
}

@Model
final class PendingGoldDeletion {
    var syncID: String

    init(_ id: String) { syncID = id }
}

struct GoldTradeDraft {
    var isBuy: Bool
    var kind: GoldKind
    var chi: Decimal?
    var pricePerChi: Int64?
    var date: Date
    var note: String
}

@MainActor
enum GoldTradeStore {
    private static func rows(in context: ModelContext) throws -> [StoredGoldTrade] {
        try context.fetch(FetchDescriptor<StoredGoldTrade>(sortBy: [
            SortDescriptor(\.date, order: .reverse), SortDescriptor(\.entryOrder, order: .reverse)
        ]))
    }

    static func trades(in context: ModelContext) throws -> [GoldTrade] {
        try rows(in: context).map { try $0.trade() }
    }

    static func ledger(in context: ModelContext) throws -> GoldLedger {
        try GoldTrades.ledger(trades(in: context), prices: PriceStore.shared.latestGold(in: context))
    }

    static func newDraft(in context: ModelContext) throws -> GoldTradeDraft {
        let kind = try trades(in: context).first?.kind ?? .sjc
        let price = try suggestedPrice(isBuy: true, kind: kind, in: context)
        return GoldTradeDraft(isBuy: true, kind: kind, chi: nil, pricePerChi: price, date: Date(), note: "")
    }

    static func suggestedPrice(isBuy: Bool, kind: GoldKind, in context: ModelContext) throws -> Int64? {
        let prices = try PriceStore.shared.latestGold(in: context)
        guard let quote = Prices.goldQuote(for: kind, prices: prices, now: Date())?.price else { return nil }
        return (isBuy ? quote.sell : quote.buy) / 10
    }

    static func save(_ draft: GoldTradeDraft, editing id: String?, in context: ModelContext) throws {
        guard let chi = draft.chi, let price = draft.pricePerChi else { throw GoldTradeError.invalid }
        let rows = try Self.rows(in: context)
        let old = rows.first { $0.syncID == id }
        guard id == nil || old != nil else { throw AssetError.save }
        let order = old?.entryOrder ?? ((rows.map(\.entryOrder).max() ?? 0) + 1)
        let trade = GoldTrade(id: id ?? UUID().uuidString, isBuy: draft.isBuy, kind: draft.kind,
                              chi: chi, pricePerChi: price, date: Prices.calendar.startOfDay(for: draft.date),
                              order: order, note: draft.note)
        let others = try rows.filter { $0.syncID != id }.map { try $0.trade() }
        _ = try GoldTrades.ledger(others + [trade], prices: [:])
        try AfterSave.begin(in: context)
        if rows.isEmpty { try linkCard(in: context) }
        if let old { context.delete(old) }
        context.insert(StoredGoldTrade(trade))
        try AfterSave.commit(in: context)
    }

    static func delete(id: String, in context: ModelContext) throws {
        let rows = try Self.rows(in: context)
        guard let old = rows.first(where: { $0.syncID == id }) else { throw AssetError.save }
        let others = try rows.filter { $0.syncID != id }.map { try $0.trade() }
        _ = try GoldTrades.ledger(others, prices: [:])
        try AfterSave.begin(in: context)
        if others.isEmpty {
            let assets = try context.fetch(FetchDescriptor<StoredAsset>())
            if let card = assets.first(where: { $0.usesGoldTrades }) {
                card.usesGoldTrades = false
            }
        }
        context.insert(PendingGoldDeletion(id))
        context.delete(old)
        try AfterSave.commit(in: context)
    }

    static func firstLinkTarget(in context: ModelContext) throws -> AssetSnapshot? {
        guard try context.fetchCount(FetchDescriptor<StoredGoldTrade>()) == 0 else { return nil }
        let cards = try AssetStore.load(in: context)
        guard let target = try firstLinkTarget(among: sortedAssets(in: context), in: context) else { return nil }
        return cards.first { $0.id == target.persistentModelID }
    }

    private static func sortedAssets(in context: ModelContext) throws -> [StoredAsset] {
        try context.fetch(FetchDescriptor<StoredAsset>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.name)]))
    }

    private static func firstLinkTarget(among assets: [StoredAsset], in context: ModelContext) throws -> StoredAsset? {
        let book = assets.first { $0.syncKey == "gold-book" }
        var candidate: StoredAsset?
        for asset in assets where asset.role == nil {
            let holdings = try asset.holdings()
            guard holdings.coinIDs.isEmpty else { continue }
            if !holdings.isEmpty {
                candidate = asset
                break
            }
            if asset.name.caseInsensitiveCompare("Vàng") == .orderedSame { candidate = asset }
        }
        if candidate == nil, let book, book.role == nil, book.amount == 0,
           (book.entries ?? []).isEmpty, (book.otherEntries ?? []).isEmpty, try book.holdings().isEmpty,
           try !context.fetch(FetchDescriptor<StoredRecurring>()).contains(where: { $0.asset === book }) {
            candidate = book
        }
        return candidate
    }

    static func linkCard(in context: ModelContext) throws {
        let stored = try sortedAssets(in: context)
        let assets = stored.isEmpty ? AssetStore.initialCards() : stored
        let candidate = try firstLinkTarget(among: assets, in: context)
        // Seed and link in the first trade's save, after all throwing reads.
        if stored.isEmpty {
            for asset in assets { context.insert(asset) }
        }
        let card: StoredAsset
        if let existing = candidate {
            card = existing
        } else {
            var name = "Vàng"
            var index = 1
            while assets.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                name = index == 1 ? "Sổ vàng" : "Sổ vàng \(index)"
                index += 1
            }
            card = StoredAsset(name: name, colorIndex: 2, sortOrder: (assets.last?.sortOrder ?? 0) + 1)
            // Only a new card: the key is the identity other devices already know an existing card by.
            if !assets.contains(where: { $0.syncKey == "gold-book" }) { card.syncKey = "gold-book" }
            context.insert(card)
        }
        card.usesGoldTrades = true
    }

    static func sheetGold(in context: ModelContext) throws -> SheetGold? {
        let trades = try trades(in: context)
        let deleted = try context.fetch(FetchDescriptor<PendingGoldDeletion>()).map(\.syncID)
        guard !trades.isEmpty || !deleted.isEmpty else { return nil }
        return try SheetGold(trades: trades.reversed(), prices: PriceStore.shared.latestGold(in: context),
                             deletedIDs: deleted)
    }

    static func wallet(in context: ModelContext) throws -> (chi: Decimal, value: HoldingValue, positions: [GoldPosition]) {
        let trades = try trades(in: context)
        let prices = try PriceStore.shared.latestGold(in: context)
        let positions = try GoldTrades.ledger(trades, prices: prices).positions
        let chi = positions.reduce(Decimal.zero) { $0 + $1.chi }
        let date = positions.isEmpty ? trades.first?.date : positions.compactMap { $0.quote?.price.day }.min()
        let amount = date == nil ? nil : Portfolio.total(positions.compactMap(\.value))
        let value = HoldingValue(amount: amount, priceDate: date, goldKind: positions.first?.quote?.kind, missingCoins: [])
        return (chi, value, positions)
    }
}
