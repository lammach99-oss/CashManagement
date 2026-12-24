import Foundation
import SwiftData

@Model
final class StoredAsset {
    var name: String
    var isAutomatic: Bool
    var amount: Int64 = 0
    var updatedAt: Date?
    var colorIndex: Int
    var sortOrder: Int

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
}
