import CashCore
import Foundation
import SwiftData

@Model
final class StoredAsset {
    @Relationship(deleteRule: .nullify, inverse: \StoredNotice.card) var entries: [StoredNotice]?
    @Relationship(deleteRule: .nullify, inverse: \EntryPreference.lastCard) var preferences: [EntryPreference]?
    var lastTypedAt: Date?
    var name: String
    var isAutomatic: Bool
    var amount: Int64 = 0
    var shortfall: Int64 = 0
    var updatedAt: Date?
    var holdingsData: Data?
    var usesGoldTrades: Bool = false
    var colorIndex: Int
    var sortOrder: Int

    func holdings() throws -> [Holding] {
        guard let holdingsData else { return [] }
        return try JSONDecoder().decode([Holding].self, from: holdingsData)
    }

    func remember(_ value: HoldingValue) {
        guard let current = value.amount else { return }
        if amount != current { amount = current }
        if updatedAt != value.priceDate { updatedAt = value.priceDate }
    }

    init(name: String, isAutomatic: Bool = false, colorIndex: Int, sortOrder: Int) {
        self.name = name
        self.isAutomatic = isAutomatic
        self.colorIndex = colorIndex
        self.sortOrder = sortOrder
    }
}

struct AssetSnapshot: Identifiable, Hashable {
    let id: PersistentIdentifier
    let name: String
    let amount: Int64
    let updatedAt: Date?
    let colorIndex: Int
    let isAutomatic: Bool
    let percent: Int
    let holdings: [Holding]
    let priceDate: Date?
    let goldKind: GoldKind?
    let usesGoldTrades: Bool
    let goldPositions: [GoldPosition]
}
