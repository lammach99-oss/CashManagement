import CashCore
import Foundation
import SwiftData

enum AssetError: LocalizedError {
    case linkedGold
    case emptyName, duplicateName, invalidAmount, invalidHoldings, automatic, missing, save

    var errorDescription: String? {
        switch self {
        case .linkedGold: return "Thẻ này đang dùng sổ vàng. Hãy chỉnh giao dịch trong sổ vàng."
        case .emptyName: return "Hãy nhập tên tài sản."
        case .duplicateName: return "Tên tài sản này đã có. Hãy chọn tên khác."
        case .invalidAmount: return "Số tiền không hợp lệ."
        case .invalidHoldings: return "Số lượng hoặc loại tài sản không hợp lệ."
        case .automatic: return "Danh mục này nhận số dư từ thông báo Techcombank nên không xóa được."
        case .missing: return "Không tìm thấy tài sản này."
        case .save: return "Không lưu được thay đổi. Hãy thử lại."
        }
    }
}

@MainActor
enum AssetStore {
    static let didChange = Notification.Name("CashManagement.AssetsChanged")

    static func initialCards() -> [StoredAsset] {
        let seeds = [
            ("Techcombank", 6), ("Tiền mặt, MoMo", 3), ("Tiết kiệm", 0),
            ("Chứng khoán", 1), ("Vàng", 2), ("Quỹ mở", 4), ("Crypto", 5)
        ]
        return seeds.enumerated().map { order, seed in
            StoredAsset(name: seed.0, isAutomatic: order == 0, colorIndex: seed.1, sortOrder: order)
        }
    }

    static func load(in context: ModelContext) throws -> [AssetSnapshot] {
        var assets = try context.fetch(FetchDescriptor<StoredAsset>())
        // Keep the manual entry intact so removing a notice can reveal it again.
        let bank = try bankBalance(in: context)
        if assets.isEmpty {
            assets = initialCards()
            for asset in assets { context.insert(asset) }
            try save(in: context)
        }

        let rows = try assets.map { asset in
            var holdings = try asset.holdings()
            var value: HoldingValue?
            var positions = [GoldPosition]()
            var amount = asset.amount
            var updatedAt = asset.updatedAt
            if asset.usesGoldTrades {
                let gold = try GoldTradeStore.wallet(in: context)
                holdings = [.gold(chi: gold.chi)]
                positions = gold.positions
                value = gold.value
                amount = gold.value.amount ?? 0
                updatedAt = gold.value.priceDate
            } else if !holdings.isEmpty {
                value = try PriceStore.shared.value(of: holdings, in: context)
                amount = value?.amount ?? 0
                updatedAt = value?.priceDate
            } else if asset.isAutomatic, let bank, asset.updatedAt.map({ $0 <= bank.date }) ?? true {
                amount = bank.amount
                updatedAt = bank.date
            }
            return (asset: asset, amount: amount, updatedAt: updatedAt, holdings: holdings, value: value, positions: positions)
        }.sorted { lhs, rhs in
            if (lhs.updatedAt == nil) != (rhs.updatedAt == nil) { return lhs.updatedAt != nil }
            if lhs.amount != rhs.amount { return lhs.amount > rhs.amount }
            return lhs.asset.sortOrder < rhs.asset.sortOrder
        }

        let percents = Portfolio.percents(rows.map { $0.amount })
        return zip(rows, percents).map { row, percent in
            let asset = row.asset
            return AssetSnapshot(id: asset.persistentModelID, name: asset.name, amount: row.amount,
                                 updatedAt: row.updatedAt, colorIndex: asset.colorIndex,
                                 isAutomatic: asset.isAutomatic, percent: percent,
                                 holdings: row.holdings, priceDate: row.value?.priceDate,
                                 goldKind: row.value?.goldKind, usesGoldTrades: asset.usesGoldTrades,
                                 goldPositions: row.positions)
        }
    }

    /// The wallet as shown in the app, so both totals agree. Categories never filled in are left out.
    static func sheetAssets(in context: ModelContext) throws -> [SheetAsset] {
        try load(in: context).compactMap { asset in
            guard let updated = asset.updatedAt else { return nil }
            return SheetAsset(name: asset.name, amount: asset.amount, percent: asset.percent, updated: updated)
        }
    }

    static func bankBalance(in context: ModelContext) throws -> BankBalance? {
        let source = BankSource.techcombank.rawValue
        let descriptor = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.source == source && $0.processed && $0.reviewReason == nil && $0.balance != nil
        })
        let notices = try context.fetch(descriptor)
        return Portfolio.bankBalance(notices.compactMap { notice in
            // A late repeat must not bring back an older balance.
            guard !notice.possibleDuplicate || notice.matchedEntryID != nil, let balance = notice.balance else { return nil }
            return BalanceReading(account: notice.accountLast4, balance: balance, date: notice.receivedAt)
        })
    }

    static func monthSummary(now: Date, calendar: Calendar, in context: ModelContext) throws -> MonthSummary {
        let month = Ledger.month(of: now, calendar: calendar)
        let end = calendar.dateInterval(of: .month, for: now)?.end ?? Date.distantFuture
        let notices = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.receivedAt >= month && $0.receivedAt < end
        }))
        return Ledger.summary(notices.map { NoticeSnapshot($0).ledgerItem }, month: month, calendar: calendar)
    }

    /// Adds and subtracts from the balance at save time, which a new notice may have changed since the sheet opened.
    static func apply(_ entry: Int64, mode: EntryMode, id: PersistentIdentifier, in context: ModelContext) throws {
        guard let current = try load(in: context).first(where: { $0.id == id }) else { throw AssetError.missing }
        guard let amount = Portfolio.result(current: current.amount, entry: entry, mode: mode)
        else { throw AssetError.invalidAmount }
        try setAmount(amount, id: id, in: context)
    }

    static func setAmount(_ amount: Int64, id: PersistentIdentifier, in context: ModelContext) throws {
        guard (0...Portfolio.maximumAmount).contains(amount) else { throw AssetError.invalidAmount }
        let asset = try find(id, in: context)
        guard !asset.usesGoldTrades else { throw AssetError.linkedGold }
        asset.holdingsData = nil
        asset.amount = amount
        asset.shortfall = 0
        asset.updatedAt = Date()
        asset.lastTypedAt = asset.updatedAt
        try save(in: context)
    }

    static func setHoldings(_ holdings: [Holding], id: PersistentIdentifier, in context: ModelContext) throws {
        let asset = try find(id, in: context)
        guard !asset.usesGoldTrades else { throw AssetError.linkedGold }
        guard !asset.isAutomatic else { throw AssetError.invalidHoldings }
        let previous = try asset.holdings()
        guard previous != holdings else { return }
        for holding in holdings {
            switch holding {
            case .gold(let chi):
                guard !chi.isNaN, chi > 0 else { throw AssetError.invalidHoldings }
            case .coin(let id, let quantity):
                guard !quantity.isNaN, quantity > 0, Coins.all.contains(where: { $0.id == id })
                else { throw AssetError.invalidHoldings }
            }
        }

        // Freeze the latest valuation when switching back to manual entry.
        let value = try PriceStore.shared.value(of: holdings.isEmpty ? previous : holdings, in: context)
        if holdings.isEmpty {
            asset.holdingsData = nil
        } else {
            asset.holdingsData = try JSONEncoder().encode(holdings)
        }
        if previous.isEmpty || holdings.isEmpty {
            asset.lastTypedAt = Date()
            asset.shortfall = 0
        }
        asset.remember(value)
        try save(in: context)
        if !holdings.isEmpty && (value.amount == nil || holdings.coinIDs != previous.coinIDs) {
            Task { await PriceStore.shared.refresh(force: true) }
        }
    }

    static func add(name: String, in context: ModelContext) throws -> PersistentIdentifier {
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        let name = try validated(name, among: assets)
        var counts = Array(repeating: 0, count: 8)
        for asset in assets { counts[asset.colorIndex] += 1 }
        let color = counts.indices.min { counts[$0] < counts[$1] } ?? 0
        let order = (assets.map(\.sortOrder).max() ?? -1) + 1
        let asset = StoredAsset(name: name, colorIndex: color, sortOrder: order)
        context.insert(asset)
        try save(in: context)
        return asset.persistentModelID
    }

    static func rename(_ name: String, id: PersistentIdentifier, in context: ModelContext) throws {
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        guard let asset = assets.first(where: { $0.persistentModelID == id }) else { throw AssetError.missing }
        asset.name = try validated(name, among: assets.filter { $0.persistentModelID != id })
        try save(in: context)
    }

    static func delete(id: PersistentIdentifier, in context: ModelContext) throws {
        let asset = try find(id, in: context)
        guard !asset.usesGoldTrades else { throw AssetError.linkedGold }
        // Also keeps the store from becoming empty, which load() treats as a first launch.
        guard !asset.isAutomatic else { throw AssetError.automatic }
        context.delete(asset)
        try save(in: context)
    }

    private static func find(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredAsset {
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        guard let asset = assets.first(where: { $0.persistentModelID == id }) else { throw AssetError.missing }
        return asset
    }

    private static func validated(_ name: String, among assets: [StoredAsset]) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AssetError.emptyName }
        guard !assets.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
        else { throw AssetError.duplicateName }
        return trimmed
    }

    static func save(in context: ModelContext) throws {
        do {
            try context.save()
            NotificationCenter.default.post(name: didChange, object: nil)
        } catch {
            context.rollback()
            throw AssetError.save
        }
    }
}
