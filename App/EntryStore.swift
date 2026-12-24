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

@MainActor
enum EntryStore {
    static func cards(in context: ModelContext) throws -> [AssetSnapshot] {
        try AssetStore.load(in: context).filter { $0.holdings.isEmpty && !$0.usesGoldTrades }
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

    static func peers(_ amount: Int64, previous: Int64? = nil, in context: ModelContext) throws -> [StoredNotice] {
        let old = previous ?? amount
        return try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.reviewReason == nil && ($0.amount == amount || $0.amount == old)
        }))
    }

    /// Work only on prefetched rows, including a new record or the original about to be deleted.
    static func recount(_ amount: Int64, direction: String, in rows: [StoredNotice], deleting: StoredNotice? = nil) {
        var manual = [Date]()
        var notices = [StoredNotice]()
        var banks = [DuplicateRule.Bank]()
        for row in rows where row.amount == amount && row.direction == direction {
            if row.isManual {
                if row !== deleting { manual.append(row.receivedAt) }
            } else if let input = row.input {
                notices.append(row)
                banks.append(.init(input, balance: row.balance, group: row.repeatGroup,
                                   arrivedAt: row.arrivedAt, countedByUser: row.countedByUser))
            }
        }
        let index = notices.firstIndex { $0 === deleting }
        let decisions = DuplicateRule.recount(banks, manual: manual, deleting: index)
        for (row, decision) in zip(notices, decisions) where row !== deleting {
            if row.arrivedAt == nil { row.arrivedAt = row.receivedAt }
            if row.repeatGroup != decision.group { row.repeatGroup = decision.group }
            if row.receivedAt != decision.receivedAt { row.receivedAt = decision.receivedAt }
            if row.matchesEntry != decision.matchesEntry { row.matchesEntry = decision.matchesEntry }
            if row.possibleDuplicate != decision.possibleDuplicate { row.possibleDuplicate = decision.possibleDuplicate }
        }
    }

    private struct Change {
        let record: StoredNotice?
        let amount: Int64
        var card: StoredAsset?
        var enteredAt: Date?
        var delta: Int64 = 0
        var preview: WalletPreview?
        var available: Int64 = 0
    }

    private static func prepare(_ draft: EntryDraft, editing id: PersistentIdentifier?,
                                in context: ModelContext) throws -> Change {
        guard let amount = draft.amount, (1...Portfolio.maximumAmount).contains(amount) else { throw EntryError.amount }
        guard draft.date <= Date() else { throw EntryError.invalidDate }
        let row = try id.map { try editable($0, in: context) }
        var change = Change(record: row, amount: amount)
        if case .asset(let cardID) = draft.card {
            let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == cardID })
            guard let card = try context.fetch(query).first, card.selectableForEntry else { throw AssetError.missing }
            change.card = card
        }
        let bank = change.card?.isAutomatic == true ? try AssetStore.bankBalance(in: context) : nil
        if let row, row.card === change.card, row.amount == amount, row.direction == draft.direction.rawValue {
            change.enteredAt = row.enteredAt
            change.delta = row.cardDelta
            if let card = change.card { change.preview = .remaining(card.wallet(bank: bank).amount) }
            return change
        }
        guard let card = change.card else { return change }
        let wallet = card.wallet(bank: bank, excluding: row)
        let date = (row?.card === card ? row?.enteredAt : nil) ?? Date()
        guard let posting = wallet.posting(amount, draft.direction, at: date) else { throw AssetError.invalidAmount }
        change.enteredAt = date
        change.delta = posting.delta
        change.preview = posting.preview
        change.available = wallet.amount
        return change
    }

    static func preview(_ draft: EntryDraft, editing id: PersistentIdentifier?,
                        in context: ModelContext) throws -> WalletPreview? {
        try prepare(draft, editing: id, in: context).preview
    }

    private static func warnings(_ draft: EntryDraft, change: Change, peers: [StoredNotice],
                                 in context: ModelContext) throws -> [EntryWarning] {
        var warnings: [EntryWarning] = []
        if let bank = peers.filter({
            !$0.isManual && !$0.countedByUser && $0.amount == change.amount && $0.direction == draft.direction.rawValue &&
            abs($0.receivedAt.timeIntervalSince(draft.date)) <= DuplicateRule.manualWindow
        }).max(by: { $0.receivedAt < $1.receivedAt }) {
            warnings.append(.possibleDuplicate(NoticeSnapshot(bank)))
        }
        if let row = change.record, let old = row.card, old !== change.card, old.selectableForEntry, row.cardDelta > 0 {
            let bank = old.isAutomatic ? try AssetStore.bankBalance(in: context) : nil
            let wallet = old.wallet(bank: bank)
            if let entered = row.enteredAt, entered > wallet.anchor, row.cardDelta > wallet.amount {
                warnings.append(.notEnough(card: old.name, balance: wallet.amount))
            }
        }
        if let card = change.card, case .missing = change.preview {
            warnings.append(.notEnough(card: card.name, balance: change.available))
        }
        return warnings
    }

    static func warnings(for draft: EntryDraft, editing id: PersistentIdentifier?,
                         in context: ModelContext) throws -> [EntryWarning] {
        let change = try prepare(draft, editing: id, in: context)
        return try warnings(draft, change: change, peers: peers(change.amount, in: context), in: context)
    }

    @discardableResult
    static func save(_ draft: EntryDraft, editing id: PersistentIdentifier?, accepting: [EntryWarning],
                     in context: ModelContext) throws -> PersistentIdentifier {
        let change = try prepare(draft, editing: id, in: context)
        let category = try resolveCategory(draft.categoryID, direction: draft.direction, in: context)
        var rows = try peers(change.amount, previous: change.record?.amount, in: context)
        let required = try warnings(draft, change: change, peers: rows, in: context)
        guard required.allSatisfy({ accepting.contains($0) }) else { throw EntryError.confirm }
        let preference = try context.fetch(FetchDescriptor<EntryPreference>()).first ?? EntryPreference()
        let row = change.record ?? StoredNotice(manualAt: draft.date)
        let oldAmount = row.amount, oldDirection = row.direction

        if change.record == nil { context.insert(row) }
        if preference.modelContext == nil { context.insert(preference) }
        preference.lastCard = change.card
        if row.syncID == nil { row.syncID = UUID().uuidString }
        row.card = change.card
        row.enteredAt = change.enteredAt
        row.cardDelta = change.delta
        row.receivedAt = draft.date
        row.amount = change.amount
        row.direction = draft.direction.rawValue
        row.memo = draft.content
        row.categoryID = category?.id
        row.categoryName = category?.name
        row.isManual = true
        row.processed = true
        row.reviewReason = nil
        if let oldAmount, let oldDirection, oldAmount != change.amount || oldDirection != row.direction {
            recount(oldAmount, direction: oldDirection, in: rows)
        }
        if !rows.contains(where: { $0 === row }) { rows.append(row) }
        recount(change.amount, direction: draft.direction.rawValue, in: rows)
        try commit(in: context)
        return row.persistentModelID
    }

    static func countDuplicate(id: PersistentIdentifier, in context: ModelContext) throws {
        let row = try record(id, in: context)
        guard row.possibleDuplicate, let amount = row.amount, let direction = row.direction else { return }
        let rows = try peers(amount, in: context)
        row.countedByUser = true
        recount(amount, direction: direction, in: rows)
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
            try context.save()
            NotificationCenter.default.post(name: NoticeStore.didChange, object: nil)
        } catch {
            context.rollback()
            throw AssetError.save
        }
    }
}
