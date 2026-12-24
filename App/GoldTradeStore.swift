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
        guard let quote = prices[kind] ?? prices[.sjc] ?? prices[.ring] else { return nil }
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
        if rows.isEmpty { try linkCard(in: context) }
        if let old { context.delete(old) }
        context.insert(StoredGoldTrade(trade))
        try AssetStore.save(in: context)
    }

    static func delete(id: String, in context: ModelContext) throws {
        let rows = try Self.rows(in: context)
        guard let old = rows.first(where: { $0.syncID == id }) else { throw AssetError.save }
        let others = try rows.filter { $0.syncID != id }.map { try $0.trade() }
        _ = try GoldTrades.ledger(others, prices: [:])
        if others.isEmpty {
            let assets = try context.fetch(FetchDescriptor<StoredAsset>())
            assets.first(where: { $0.usesGoldTrades })?.usesGoldTrades = false
        }
        context.insert(PendingGoldDeletion(id))
        context.delete(old)
        try AssetStore.save(in: context)
    }

    private static func linkCard(in context: ModelContext) throws {
        _ = try AssetStore.load(in: context) // Seed the wallet on first launch.
        let assets = try context.fetch(FetchDescriptor<StoredAsset>(sortBy: [SortDescriptor(\.sortOrder)]))
        let existing = try assets.first { asset in
            try asset.holdings().contains {
                if case .gold = $0 { return true }
                return false
            }
        }
        if let card = existing ?? assets.first(where: { $0.name.caseInsensitiveCompare("Vàng") == .orderedSame }) {
            card.usesGoldTrades = true
        } else {
            let card = StoredAsset(name: "Vàng", colorIndex: 2, sortOrder: (assets.last?.sortOrder ?? 0) + 1)
            card.usesGoldTrades = true
            context.insert(card)
        }
    }

    static func sheetGold(in context: ModelContext) throws -> SheetGold? {
        let trades = try trades(in: context)
        let deleted = try context.fetch(FetchDescriptor<PendingGoldDeletion>()).map(\.syncID)
        guard !trades.isEmpty || !deleted.isEmpty else { return nil }
        return try SheetGold(trades: trades.reversed(), prices: PriceStore.shared.latestGold(in: context),
                             deletedIDs: deleted)
    }

    static func wallet(in context: ModelContext) throws -> (chi: Decimal, value: HoldingValue) {
        let trades = try trades(in: context)
        let prices = try PriceStore.shared.latestGold(in: context)
        let positions = try GoldTrades.ledger(trades, prices: prices).positions
        let chi = positions.reduce(Decimal.zero) { $0 + $1.chi }
        let kinds = positions.compactMap { position -> GoldKind? in
            if prices[position.kind] != nil { return position.kind }
            if prices[.sjc] != nil { return .sjc }
            return prices[.ring] == nil ? nil : .ring
        }
        let date = positions.isEmpty ? trades.first?.date : kinds.compactMap { prices[$0]?.day }.min()
        let amount = date == nil ? nil : Portfolio.total(positions.compactMap(\.value))
        return (chi, HoldingValue(amount: amount, priceDate: date, goldKind: kinds.first, missingCoins: []))
    }
}
