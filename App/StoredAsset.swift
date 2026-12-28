import CashCore
import Foundation
import SwiftData

@Model
final class StoredAsset {
    @Relationship(deleteRule: .nullify, inverse: \StoredNotice.card) var entries: [StoredNotice]?
    @Relationship(deleteRule: .nullify, inverse: \StoredNotice.otherCard) var otherEntries: [StoredNotice]?
    @Relationship(deleteRule: .nullify, inverse: \EntryPreference.lastCard) var preferences: [EntryPreference]?
    var syncKey: String?
    var name: String
    var isAutomatic: Bool
    var walletRole: String?
    var amount: Int64 = 0
    var updatedAt: Date?
    var holdingsData: Data?
    var holdingsUpdatedAt: Date?
    var usesGoldTrades: Bool = false
    var colorIndex: Int
    var sortOrder: Int

    func holdings() throws -> [Holding] {
        guard let holdingsData else { return [] }
        return try JSONDecoder().decode([Holding].self, from: holdingsData)
    }

    var selectableForEntry: Bool { holdingsData == nil && !usesGoldTrades }

    var role: WalletRole? {
        isAutomatic ? .automatic : walletRole.flatMap(WalletRole.init(rawValue:))
    }

    var postingCard: Money.Card {
        Money.Card(id: persistentModelID, role: role, typed: amount, updatedAt: updatedAt,
                   selectable: selectableForEntry)
    }

    func wallet(bank: BankBalance?) -> WalletBalance {
        let rows = (entries ?? []) + (otherEntries ?? [])
        return postingCard.wallet(rows.compactMap(\.postingRow), bank: bank)
    }

    init(name: String, isAutomatic: Bool = false, colorIndex: Int, sortOrder: Int) {
        syncKey = UUID().uuidString
        self.name = name
        walletRole = ""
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
    let role: WalletRole?
    let percent: Int
    let holdings: [Holding]
    let priceDate: Date?
    let goldKind: GoldKind?
    let usesGoldTrades: Bool
    let goldPositions: [GoldPosition]
}
