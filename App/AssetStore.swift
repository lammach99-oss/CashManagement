import CashCore
import Foundation
import SwiftData

extension AssetSnapshot {
    var hasUnpricedHolding: Bool {
        !holdings.isEmpty && (priceDate == nil || goldPositions.contains { $0.value == nil })
    }
}

enum AssetError: LocalizedError {
    case missingPrice, linkedGold, olderPicture, partialExpense, moMoCard, moMoBank
    case emptyName, duplicateName, invalidAmount, invalidHoldings, automatic, missing, save

    var errorDescription: String? {
        switch self {
        case .moMoCard: return "Thẻ nhận thông báo MoMo không thể lưu số lượng."
        case .moMoBank: return "Hãy chọn thẻ khác để lưu số dư MoMo."
        case .olderPicture: return "Số dư trên thẻ mới hơn ảnh này. Hãy chụp ảnh mới."
        case .partialExpense: return "Có khoản chi sau lúc chụp chưa được trừ đủ vào thẻ. Hãy chụp ảnh mới."
        case .missingPrice: return "Chưa có giá coin. Hãy nhập tiền nhận về hoặc thử lại sau."
        case .linkedGold: return "Thẻ này đang dùng sổ vàng. Hãy chỉnh giao dịch trong sổ vàng."
        case .emptyName: return "Hãy nhập tên thẻ."
        case .duplicateName: return "Tên thẻ này đã có. Hãy chọn tên khác."
        case .invalidAmount: return "Số tiền không hợp lệ."
        case .invalidHoldings: return "Số lượng hoặc loại tài sản không hợp lệ."
        case .automatic: return "Thẻ này nhận số dư từ thông báo \(BankSource.techcombank.profile.name) nên không xóa được."
        case .missing: return "Không tìm thấy thẻ này."
        case .save: return "Không lưu được thay đổi. Hãy thử lại."
        }
    }
}

@MainActor
enum AssetStore {
    static func initialCards() -> [StoredAsset] {
        let seeds = [
            (BankSource.techcombank.profile.walletName, 6), (BankSource.momo.profile.walletName, 3), ("Tiết kiệm", 0),
            ("Chứng khoán", 1), ("Vàng", 2), ("Quỹ mở", 4), ("Crypto", 5)
        ]
        return seeds.enumerated().map { order, seed in
            let card = StoredAsset(name: seed.0, isAutomatic: order == 0, colorIndex: seed.1, sortOrder: order)
            if order == 1 { card.walletRole = BankSource.momo.profile.wallet.rawValue }
            return card
        }
    }

    static func load(in context: ModelContext) throws -> [AssetSnapshot] {
        var assets = try context.fetch(FetchDescriptor<StoredAsset>())
        let bank = try bankBalance(in: context)
        if assets.isEmpty {
            try AfterSave.begin(in: context)
            assets = initialCards()
            for asset in assets { context.insert(asset) }
            do { try AfterSave.saveOnly(context) }
            catch { throw AssetError.save }
        }

        let rows = try assets.map { asset in
            var holdings = try asset.holdings()
            var value: HoldingValue?
            var positions = [GoldPosition]()
            let amount: Int64
            let updatedAt: Date?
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
            } else {
                let wallet = asset.wallet(bank: bank)
                amount = wallet.amount
                updatedAt = wallet.updatedAt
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
                                 isAutomatic: asset.isAutomatic, role: asset.role, percent: percent,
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
        let descriptor = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.reviewReason == nil && $0.balance != nil
        })
        return Money.bankBalance(try context.fetch(descriptor).compactMap(\.postingRow))
    }

    static func monthSummary(now: Date, calendar: Calendar, in context: ModelContext) throws -> PeriodTotals {
        let month = Ledger.month(of: now, calendar: calendar)
        let end = calendar.dateInterval(of: .month, for: now)?.end ?? Date.distantFuture
        let notices = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.receivedAt >= month && $0.receivedAt < end
        }))
        return Ledger.summary(notices.map { NoticeSnapshot($0).ledgerItem }, month: month, calendar: calendar)
    }

    /// Adds and subtracts from the balance at save time, which a new notice may have changed since the sheet opened.
    static func apply(_ entry: Int64, mode: EntryMode, id: PersistentIdentifier,
                      moneyMoved: Int64? = nil, in context: ModelContext) throws {
        guard let current = try load(in: context).first(where: { $0.id == id }) else { throw AssetError.missing }
        guard let amount = Portfolio.result(current: current.amount, entry: entry, mode: mode)
        else { throw AssetError.invalidAmount }
        // Only the manual editor can switch a holding back to a typed amount.
        let asset = try find(id, in: context)
        guard !asset.usesGoldTrades else { throw AssetError.linkedGold }
        try write(amount, to: asset, at: Date(), assignMoMo: false, moneyMoved: moneyMoved, in: context)
    }

    static func pictureBalance(_ amount: Int64, id: PersistentIdentifier, asOf date: Date?,
                               in context: ModelContext) throws -> WalletBalance {
        let asset = try find(id, in: context)
        let taken = try pictureDate(date, for: asset, in: context)
        let card = Money.Card(id: id, role: asset.role, typed: amount, updatedAt: taken)
        let rows = (asset.entries ?? []) + (asset.otherEntries ?? [])
        return card.wallet(rows.compactMap(\.postingRow), bank: nil)
    }

    private static func pictureDate(_ date: Date?, for asset: StoredAsset, in context: ModelContext) throws -> Date {
        guard !asset.usesGoldTrades else { throw AssetError.linkedGold }
        guard asset.selectableForEntry else { throw AssetError.invalidHoldings }
        let now = Date()
        let taken = min(date ?? now, now)
        if let typed = asset.updatedAt, taken < typed { throw AssetError.olderPicture }
        // Bank readings win ties. A save at that same instant would silently ignore the picture.
        if asset.isAutomatic, let bank = try bankBalance(in: context), taken <= bank.date {
            throw AssetError.olderPicture
        }
        // An expense beyond the old balance kept only the part that was there. It cannot be replayed on a new one.
        guard !(asset.entries ?? []).compactMap(\.postingRow).contains(where: { row in
            guard let entered = row.enteredAt, entered > taken else { return false }
            return row.direction == .outgoing && !row.isHistoryOnly && !row.possibleDuplicate &&
                row.joinID == nil && -row.delta < row.amount
        }) else { throw AssetError.partialExpense }
        return taken
    }

    static func moMoTarget(opened: PersistentIdentifier?, among cards: [AssetSnapshot]) -> PersistentIdentifier? {
        let choices = cards.filter { !$0.isAutomatic }
        let linked = choices.filter { $0.role == .cash }
        if !linked.isEmpty { return linked.count == 1 ? linked.first?.id : nil }
        if let opened, choices.contains(where: { $0.id == opened }) { return opened }
        let named = choices.filter { $0.name.lowercased().contains("momo") }
        return named.count == 1 ? named.first?.id : nil
    }

    static func setAmount(_ amount: Int64, id: PersistentIdentifier, asOf date: Date? = nil,
                          fromMoMo: Bool = false, moneyMoved: Int64? = nil, in context: ModelContext) throws {
        guard (0...Portfolio.maximumAmount).contains(amount) else { throw AssetError.invalidAmount }
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        guard let asset = assets.first(where: { $0.persistentModelID == id }) else { throw AssetError.missing }
        if fromMoMo && asset.isAutomatic { throw AssetError.moMoBank }
        let taken = try pictureDate(date, for: asset, in: context)
        let assign = fromMoMo && !assets.contains { $0.role == .cash }
        try write(amount, to: asset, at: taken, assignMoMo: assign, moneyMoved: moneyMoved, in: context)
    }

    private static func write(_ amount: Int64, to asset: StoredAsset, at date: Date,
                              assignMoMo: Bool, moneyMoved: Int64?, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        try AfterSave.attempt(in: context) {
            let previous = try asset.holdings()
            if !previous.coinIDs.isEmpty {
                try AssetPerformanceStore.stageHoldings([], replacing: previous, on: asset, payment: nil, at: date, in: context)
            }
            if let moneyMoved {
                guard !assignMoMo else { throw AssetError.invalidAmount }
                try AssetPerformanceStore.stage(moneyMoved, for: asset, at: date, newAmount: amount, in: context)
            }
        }
        if assignMoMo { asset.walletRole = WalletRole.cash.rawValue }
        asset.holdingsData = nil
        asset.holdingsUpdatedAt = nil
        asset.amount = amount
        asset.updatedAt = date
        try AfterSave.commit(in: context)
    }

    static func setHoldings(_ holdings: [Holding], id: PersistentIdentifier, moneyMoved: Int64? = nil,
                            in context: ModelContext) throws {
        let asset = try find(id, in: context)
        guard !asset.usesGoldTrades else { throw AssetError.linkedGold }
        guard !asset.isAutomatic else { throw AssetError.invalidHoldings }
        if asset.role == .cash && !holdings.isEmpty { throw AssetError.moMoCard }
        let previous = try asset.holdings()
        guard previous != holdings else {
            if moneyMoved != nil { throw AssetError.invalidHoldings }
            return
        }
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
        let data: Data? = holdings.isEmpty ? nil : try JSONEncoder().encode(holdings)
        let now = Date()
        let remaining = (moneyMoved ?? 0) < 0 ? 0 : value.amount
        if holdings.isEmpty && remaining == nil { throw AssetError.missingPrice }
        try AfterSave.begin(in: context)
        try AssetPerformanceStore.stageHoldings(holdings, replacing: previous, on: asset,
                                                payment: moneyMoved, at: now, in: context)
        asset.holdingsData = data
        asset.holdingsUpdatedAt = holdings.isEmpty ? nil : now
        if holdings.isEmpty, let remaining {
            asset.amount = remaining
            asset.updatedAt = now
        }
        try AfterSave.commit(in: context)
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
        try AfterSave.begin(in: context)
        context.insert(asset)
        try AfterSave.commit(in: context)
        return asset.persistentModelID
    }

    static func rename(_ name: String, id: PersistentIdentifier, in context: ModelContext) throws {
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        guard let asset = assets.first(where: { $0.persistentModelID == id }) else { throw AssetError.missing }
        try AfterSave.begin(in: context)
        asset.name = try validated(name, among: assets.filter { $0.persistentModelID != id })
        try AfterSave.commit(in: context)
    }

    static func delete(id: PersistentIdentifier, in context: ModelContext) throws {
        let asset = try find(id, in: context)
        guard !asset.usesGoldTrades else { throw AssetError.linkedGold }
        // Also keeps the store from becoming empty, which load() treats as a first launch.
        guard !asset.isAutomatic else { throw AssetError.automatic }
        try AfterSave.begin(in: context)
        try AfterSave.attempt(in: context) {
            try RecurringStore.deletingCard(.asset(id), in: context)
            try AssetPerformanceStore.deleteHistory(of: asset, in: context)
            context.delete(asset)
        }
        try AfterSave.commit(in: context)
    }

    static func find(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredAsset {
        let request = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == id })
        guard let asset = try context.fetch(request).first, !asset.isDeleted else { throw AssetError.missing }
        return asset
    }

    private static func validated(_ name: String, among assets: [StoredAsset]) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AssetError.emptyName }
        guard !assets.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame })
        else { throw AssetError.duplicateName }
        return trimmed
    }
}
