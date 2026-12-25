import CashCore
import Foundation
import SwiftData

@Model
final class StoredAsset {
    @Relationship(deleteRule: .nullify, inverse: \StoredNotice.card) var entries: [StoredNotice]?
    @Relationship(deleteRule: .nullify, inverse: \EntryPreference.lastCard) var preferences: [EntryPreference]?
    var name: String
    var isAutomatic: Bool
    var amount: Int64 = 0
    var updatedAt: Date?
    var holdingsData: Data?
    var usesGoldTrades: Bool = false
    var colorIndex: Int
    var sortOrder: Int

    func holdings() throws -> [Holding] {
        guard let holdingsData else { return [] }
        return try JSONDecoder().decode([Holding].self, from: holdingsData)
    }

    var selectableForEntry: Bool { holdingsData == nil && !usesGoldTrades }

    /// `duplicates` holds the matching that saving a prospective entry would produce.
    func wallet(bank: BankBalance?, excluding row: StoredNotice? = nil,
                duplicates: [ObjectIdentifier: Bool] = [:]) -> WalletBalance {
        WalletBalance(typed: amount, updatedAt: updatedAt, bank: isAutomatic ? bank : nil,
                      entries: (entries ?? []).compactMap { entry in
            // An inherited wallet posting yields to a later typed match.
            let hidden = duplicates[ObjectIdentifier(entry)] ?? entry.possibleDuplicate
            guard entry !== row, !hidden, let date = entry.enteredAt else { return nil }
            let covered = isAutomatic ? entry.coveredAt : nil
            return (WalletBalance.postingDate(date, coveredAt: covered), entry.cardDelta)
        })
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
