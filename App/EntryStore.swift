import CashCore
import Foundation
import SwiftData

struct EntryDraft {
    var direction: Direction = .outgoing
    var amount: Int64?
    var categoryID: String?
    var content = ""
    var date = Date()
    var card: CardChoice = .none
}

enum CardChoice: Hashable {
    case none
    case asset(PersistentIdentifier)
}

enum EntryWarning: Equatable {
    case possibleDuplicate(NoticeSnapshot)
    case notEnough(card: String, balance: Int64)
}

enum EntryError: LocalizedError {
    case amount, invalidDate, unavailable, category, categoryName, confirm

    var errorDescription: String? {
        switch self {
        case .amount: return "Hãy nhập số tiền từ 1 đến \(LedgerFormat.unsignedAmount(Portfolio.maximumAmount))."
        case .invalidDate: return "Ngày giao dịch không được ở tương lai."
        case .unavailable: return "Không thể sửa giao dịch này."
        case .category: return "Danh mục không phù hợp. Hãy chọn lại."
        case .categoryName: return "Hãy nhập tên danh mục mới, không trùng tên đã có."
        case .confirm: return "Hãy xác nhận cảnh báo trước khi lưu."
        }
    }
}

@Model
final class EntryPreference {
    var lastCard: StoredAsset?

    init() {}
}

@Model
final class StoredCategory {
    var key = ""
    var name = ""
    var direction = ""

    init(_ category: SpendingCategory) {
        key = category.id
        name = category.name
        direction = category.direction.rawValue
    }
}

private extension StoredAsset {
    var selectableForEntry: Bool { holdingsData == nil && !usesGoldTrades }
}

@MainActor
enum EntryStore {
    static func cards(in context: ModelContext) throws -> [AssetSnapshot] {
        let rows = try AssetStore.load(in: context)
        let assets = try context.fetch(FetchDescriptor<StoredAsset>())
        let selectable = Set(assets.filter(\.selectableForEntry).map(\.persistentModelID))
        return rows.filter { selectable.contains($0.id) }
    }

    static func newDraft(in context: ModelContext) throws -> EntryDraft {
        let choices = try cards(in: context)
        if let last = try context.fetch(FetchDescriptor<EntryPreference>()).first {
            return EntryDraft(card: choice(for: last.lastCard, among: choices))
        }
        let cash = choices.first { $0.name == "Tiền mặt, MoMo" }
        return EntryDraft(card: cash.map { .asset($0.id) } ?? .none)
    }

    private static func choice(for card: StoredAsset?, among choices: [AssetSnapshot]) -> CardChoice {
        guard let id = card?.persistentModelID, choices.contains(where: { $0.id == id }) else { return .none }
        return .asset(id)
    }

    private static func record(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredNotice {
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.persistentModelID == id })
        guard let row = try context.fetch(query).first else { throw EntryError.unavailable }
        return row
    }

    private static func editable(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredNotice {
        let row = try record(id, in: context)
        guard row.isManual || !row.processed || row.reviewReason != nil else { throw EntryError.unavailable }
        return row
    }

    static func draft(for id: PersistentIdentifier, in context: ModelContext) throws -> EntryDraft {
        let row = try editable(id, in: context)
        let card: CardChoice
        if row.isManual {
            card = choice(for: row.card, among: try cards(in: context))
        } else {
            card = try newDraft(in: context).card
        }
        return EntryDraft(direction: row.direction.flatMap(Direction.init(rawValue:)) ?? .outgoing,
                          amount: row.amount, categoryID: row.categoryID, content: row.memo ?? "",
                          date: row.receivedAt, card: card)
    }

    private static func bankMatch(date: Date, amount: Int64, direction: Direction,
                                  in context: ModelContext) throws -> StoredNotice? {
        let start = date.addingTimeInterval(-DuplicateRule.manualWindow)
        let end = date.addingTimeInterval(DuplicateRule.manualWindow)
        return try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.receivedAt >= start && $0.receivedAt <= end && $0.processed && $0.amount == amount
        }, sortBy: [SortDescriptor(\.receivedAt, order: .reverse)])).first {
            !$0.isManual && $0.reviewReason == nil && $0.direction == direction.rawValue
        }
    }

    static func match(_ notice: StoredNotice, amount: Int64, direction: Direction,
                      excluding removed: StoredNotice? = nil, in context: ModelContext) throws {
        // A nearby entry can already be claimed by a notice outside this notice's window.
        let rows = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.amount == amount
        }))
        var entries = [String: Date]()
        var claims = [String: StoredNotice]()
        for row in rows where row !== removed && row !== notice && row.direction == direction.rawValue {
            if row.isManual, let id = row.syncID { entries[id] = row.receivedAt }
            if let id = row.matchedEntryID { claims[id] = row }
        }
        let path = DuplicateRule.matchPath(for: notice.receivedAt, entries: entries, claims: claims.mapValues(\.receivedAt))
        for (old, new) in zip(path, path.dropFirst()) {
            claims[old]?.matchedEntryID = new
        }
        notice.matchedEntryID = path.first
        notice.possibleDuplicate = !path.isEmpty
    }

    static func releaseNotice(for entry: StoredNotice, replacing draft: EntryDraft? = nil,
                              in context: ModelContext) throws {
        guard let id = entry.syncID else { return }
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.matchedEntryID == id })
        guard let notice = try context.fetch(query).first, let amount = notice.amount,
              let direction = notice.direction.flatMap(Direction.init(rawValue:)) else { return }
        if let draft, DuplicateRule.manualMatch(date: notice.receivedAt, amount: amount, direction: direction,
                                                otherDate: draft.date, otherAmount: draft.amount,
                                                otherDirection: draft.direction) { return }
        try match(notice, amount: amount, direction: direction, excluding: entry, in: context)
    }

    private struct Change {
        let record: StoredNotice?
        let amount: Int64
        let category: SpendingCategory?
        let card: StoredAsset?
        var restore: (card: StoredAsset, balance: Int64, shortfall: Int64)?
        var effect: CardEffect?
        var warnings: [EntryWarning] = []
    }

    private static func prepare(_ draft: EntryDraft, editing id: PersistentIdentifier?,
                                in context: ModelContext) throws -> Change {
        guard let amount = draft.amount, (1...Portfolio.maximumAmount).contains(amount) else { throw EntryError.amount }
        guard draft.date <= Date() else { throw EntryError.invalidDate }
        let row = try id.map { try editable($0, in: context) }
        let category = try resolveCategory(draft.categoryID, direction: draft.direction, in: context)
        let card: StoredAsset?
        switch draft.card {
        case .none: card = nil
        case .asset(let id):
            let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == id })
            guard let selected = try context.fetch(query).first, selected.selectableForEntry else {
                throw AssetError.missing
            }
            card = selected
        }
        var change = Change(record: row, amount: amount, category: category, card: card)
        if let bank = try bankMatch(date: draft.date, amount: amount, direction: draft.direction, in: context) {
            change.warnings.append(.possibleDuplicate(NoticeSnapshot(bank)))
        }
        if let row, row.card !== card, let restore = try restoration(for: row, in: context) {
            change.restore = restore
            if row.cardDelta > restore.card.amount {
                change.warnings.append(.notEnough(card: restore.card.name, balance: restore.card.amount))
            }
        }
        guard let card else { return change }
        let bank = card.isAutomatic ? try AssetStore.bankBalance(in: context) : nil
        let balance: Int64
        var previous: Int64 = 0
        var shortfall = card.shortfall
        if let row, row.card === card {
            // Once corrected, an edit on the same card must not apply the payment a second time.
            guard !corrected(row, card: card, bank: bank) else { return change }
            if row.amount == amount && row.direction == draft.direction.rawValue { return change }
            previous = row.cardDelta
            balance = card.amount
        } else if let bank, card.updatedAt.map({ $0 <= bank.date }) ?? true {
            balance = bank.amount
            shortfall = 0
        } else {
            balance = card.amount
        }
        guard let effect = CardEffect(balance: balance, amount: amount, direction: draft.direction, replacing: previous,
                                      shortfall: shortfall)
        else { throw AssetError.invalidAmount }
        if effect.notEnough {
            let available = CardEffect.undo(previous, balance: balance, shortfall: shortfall, corrected: false)?.balance ?? balance
            change.warnings.append(.notEnough(card: card.name, balance: available))
        }
        change.effect = effect
        return change
    }

    private static func corrected(_ row: StoredNotice, card: StoredAsset, bank: BankBalance?) -> Bool {
        guard let entered = row.enteredAt, card.selectableForEntry else { return true }
        return CardEffect.corrected(since: entered, typedAt: card.lastTypedAt, bankAt: bank?.date)
    }

    private static func restoration(for row: StoredNotice, in context: ModelContext) throws
        -> (card: StoredAsset, balance: Int64, shortfall: Int64)? {
        guard let card = row.card, row.cardDelta != 0 else { return nil }
        let bank = card.isAutomatic ? try AssetStore.bankBalance(in: context) : nil
        guard let original = CardEffect.undo(row.cardDelta, balance: card.amount, shortfall: card.shortfall,
                                             corrected: corrected(row, card: card, bank: bank)) else { return nil }
        return (card, original.balance, original.shortfall)
    }

    static func undo(_ row: StoredNotice, in context: ModelContext) throws {
        if let restore = try restoration(for: row, in: context) {
            restore.card.amount = restore.balance
            restore.card.shortfall = restore.shortfall
            restore.card.updatedAt = Date()
        }
    }

    static func warnings(for draft: EntryDraft, editing id: PersistentIdentifier?,
                         in context: ModelContext) throws -> [EntryWarning] {
        try prepare(draft, editing: id, in: context).warnings
    }

    @discardableResult
    static func save(_ draft: EntryDraft, editing id: PersistentIdentifier?, accepting: [EntryWarning],
                     in context: ModelContext) throws -> PersistentIdentifier {
        let change = try prepare(draft, editing: id, in: context)
        guard change.warnings.allSatisfy({ accepting.contains($0) }) else { throw EntryError.confirm }
        let preference = try context.fetch(FetchDescriptor<EntryPreference>()).first ?? EntryPreference()
        let row = change.record ?? StoredNotice(manualAt: draft.date)
        // Finish all throwing reads before changing the preference, card or entry.
        if let existing = change.record, existing.isManual {
            try releaseNotice(for: existing, replacing: draft, in: context)
        }
        if row.syncID == nil { row.syncID = UUID().uuidString }
        if change.record == nil { context.insert(row) }
        if preference.modelContext == nil { context.insert(preference) }
        preference.lastCard = change.card
        let now = Date()
        if let restore = change.restore {
            restore.card.amount = restore.balance
            restore.card.shortfall = restore.shortfall
            restore.card.updatedAt = now
        }
        if let card = change.card, let effect = change.effect {
            card.amount = effect.balance
            card.shortfall = effect.shortfall
            card.updatedAt = now
        }
        if change.card == nil || change.effect != nil {
            row.card = change.card
            row.cardDelta = change.effect?.delta ?? 0
            row.enteredAt = now
        }
        row.receivedAt = draft.date
        row.amount = change.amount
        row.direction = draft.direction.rawValue
        row.memo = draft.content
        row.categoryID = change.category?.id
        row.categoryName = change.category?.name
        row.processed = true
        row.reviewReason = nil
        row.possibleDuplicate = false
        try commit(in: context)
        return row.persistentModelID
    }

    static func countDuplicate(id: PersistentIdentifier, in context: ModelContext) throws {
        let row = try record(id, in: context)
        guard row.possibleDuplicate else { return }
        row.possibleDuplicate = false
        row.matchedEntryID = nil
        try commit(in: context)
    }

    static func categories(_ direction: Direction, in context: ModelContext) throws -> [SpendingCategory] {
        let builtIn = Categories.builtIn.filter { $0.direction == direction }
        let custom = try context.fetch(FetchDescriptor<StoredCategory>(sortBy: [SortDescriptor(\.name)]))
        return builtIn + custom.filter { $0.direction == direction.rawValue }.map {
            SpendingCategory(id: $0.key, name: $0.name, direction: direction, symbol: "tag")
        }
    }

    private static func resolveCategory(_ id: String?, direction: Direction?, in context: ModelContext) throws -> SpendingCategory? {
        guard let id else { return nil }
        guard let direction, let category = try categories(direction, in: context).first(where: { $0.id == id })
        else { throw EntryError.category }
        return category
    }

    static func setCategory(_ categoryID: String?, id: PersistentIdentifier, in context: ModelContext) throws {
        let row = try record(id, in: context)
        let direction = row.direction.flatMap(Direction.init(rawValue:))
        let value = try resolveCategory(categoryID, direction: direction, in: context)
        row.categoryID = value?.id
        row.categoryName = value?.name
        try commit(in: context)
    }

    static func addCategory(name: String, direction: Direction, in context: ModelContext) throws -> SpendingCategory {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = try categories(direction, in: context)
        guard !name.isEmpty, name.caseInsensitiveCompare("Chưa phân loại") != .orderedSame,
              !existing.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { throw EntryError.categoryName }
        let value = SpendingCategory(id: UUID().uuidString, name: name, direction: direction, symbol: "tag")
        context.insert(StoredCategory(value))
        try commit(in: context)
        return value
    }

    static func deleteCategory(id: String, in context: ModelContext) throws {
        let query = FetchDescriptor<StoredCategory>(predicate: #Predicate { $0.key == id })
        guard let own = try context.fetch(query).first else { throw EntryError.category }
        for row in try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.categoryID == id })) {
            row.categoryID = nil
            row.categoryName = nil
        }
        context.delete(own)
        try commit(in: context)
    }

    private static func commit(in context: ModelContext) throws {
        do {
            try NoticeStore.save(context)
            NotificationCenter.default.post(name: NoticeStore.didChange, object: nil)
        } catch {
            context.rollback()
            throw AssetError.save
        }
    }
}
