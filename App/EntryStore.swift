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
    var moveCreditID: String?
}

enum CardChoice: Hashable {
    case none
    case asset(PersistentIdentifier)
    case credit(PersistentIdentifier)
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

    static func creditCards(in context: ModelContext) throws -> [CreditSnapshot] {
        try CreditStore.load(in: context).filter { $0.kind == .card }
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

    static func record(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredNotice {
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
        if let credit = row.credit, credit.kind == .card, row.transferKind == nil {
            card = .credit(credit.persistentModelID)
        } else if row.isManual {
            card = row.card.map { .asset($0.persistentModelID) } ?? .none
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

    // A prospective entry uses exactly the same pairing as a saved entry.
    private static func matches(_ amount: Int64, direction: String, in rows: [StoredNotice],
                                excluding: StoredNotice? = nil, adding entry: DuplicateRule.Manual? = nil)
        -> (manual: [StoredNotice], notices: [StoredNotice], decisions: [DuplicateRule.Decision]) {
        var manual = [StoredNotice]()
        var notices = [StoredNotice]()
        var banks = [DuplicateRule.Bank]()
        // Stable tie order across fetches, including the recount before a deletion.
        let ordered = rows.sorted {
            if $0.syncID == $1.syncID { return $0.persistentModelID < $1.persistentModelID }
            return ($0.syncID ?? "") < ($1.syncID ?? "")
        }
        for row in ordered where row.amount == amount && row.direction == direction {
            if row.isManual {
                let transfer = row.transferKind.flatMap(Transfer.init(rawValue:))
                if row !== excluding, DuplicateRule.canMatch(credit: row.credit?.kind, transfer: transfer) {
                    manual.append(row)
                }
            } else if let input = row.input {
                notices.append(row)
                banks.append(.init(input, balance: row.balance, group: row.repeatGroup,
                                   arrivedAt: row.arrivedAt, countedByUser: row.countedByUser,
                                   legacyRepeat: row.repeatGroup == nil && row.possibleDuplicate && !row.matchesEntry,
                                   creditID: row.credit?.reminderID, hasTransfer: row.transferKind != nil))
            }
        }
        var entries = manual.map { DuplicateRule.Manual($0.receivedAt, creditID: $0.credit?.reminderID) }
        if let entry { entries.append(entry) }
        let index = notices.firstIndex { $0 === excluding }
        return (manual, notices, DuplicateRule.recount(banks, entries: entries, deleting: index))
    }

    /// Work only on prefetched rows, including a new record or the original about to be deleted.
    static func recount(_ amount: Int64, direction: String, in rows: [StoredNotice], deleting: StoredNotice? = nil) {
        var formerMatch: StoredNotice?
        if let deleting, deleting.isManual {
            let before = matches(amount, direction: direction, in: rows)
            if let index = before.manual.firstIndex(where: { $0 === deleting }),
               let bank = before.decisions.firstIndex(where: { $0.matchedEntry == index }) {
                formerMatch = before.notices[bank]
            }
        }
        let (manual, notices, decisions) = matches(amount, direction: direction, in: rows, excluding: deleting)
        var coverage = [Int: Date]()
        for decision in decisions {
            if let i = decision.coveredEntry { coverage[i] = decision.receivedAt }
        }
        for (i, row) in manual.enumerated() where row.coveredAt != coverage[i] {
            row.coveredAt = coverage[i]
        }
        for (row, decision) in zip(notices, decisions) where row !== deleting {
            let released = row === formerMatch && !decision.matchesEntry
            let promoted = decision.inheritsLink(hasOwn: row.credit != nil || row.transferKind != nil)
            if let deleting, released || promoted {
                if row.credit == nil, deleting.credit != nil || deleting.transferKind != nil {
                    row.credit = deleting.credit
                    row.creditAt = deleting.creditAt
                    row.isCreditOpening = deleting.isCreditOpening
                    row.transferKind = deleting.transferKind
                    row.categoryID = deleting.categoryID
                    row.categoryName = deleting.categoryName
                    // The covered date tells the wallet whether a bank reading already includes it.
                    if let card = deleting.card {
                        row.card = card
                        row.enteredAt = deleting.enteredAt
                        row.coveredAt = deleting.coveredAt
                        row.cardDelta = deleting.cardDelta
                    }
                } else if released, deleting.credit == nil, row.categoryID == nil, row.categoryName == nil {
                    row.categoryID = deleting.categoryID
                    row.categoryName = deleting.categoryName
                }
            }
            if row.possibleDuplicate != decision.possibleDuplicate || row.receivedAt != decision.receivedAt {
                row.credit?.updatedAt = Date()
            }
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
        var purchase: StoredCredit?
        var moveCreditID: String?
        var creditAt: Date?
        var enteredAt: Date?
        var delta: Int64 = 0
        var preview: WalletPreview?
        var available: Int64 = 0
        var match: StoredNotice?
    }

    private static func prepare(_ draft: EntryDraft, editing id: PersistentIdentifier?,
                                in context: ModelContext) throws -> Change {
        guard let amount = draft.amount, (1...Portfolio.maximumAmount).contains(amount) else { throw EntryError.amount }
        guard draft.date <= Date() else { throw EntryError.invalidDate }
        let row = try id.map { try editable($0, in: context) }
        var change = Change(record: row, amount: amount)
        // Payments and borrowing use a wallet independently of the linked credit.
        let isMove = row?.transferKind != nil || (row?.credit != nil && row?.credit?.kind != .card)
        change.moveCreditID = isMove ? row?.credit?.reminderID : draft.moveCreditID
        if isMove {
            guard row?.direction == draft.direction.rawValue else { throw CreditError.move }
            if case .credit = draft.card { throw CreditError.move }
        }
        if case .credit(let creditID) = draft.card {
            let credit = try CreditStore.find(creditID, in: context)
            guard credit.kind == .card else { throw CreditError.move }
            let now = Date()
            let since = (row?.credit === credit ? row?.creditAt : nil) ?? now
            let item = LedgerItem(id: creditID, date: draft.date, direction: draft.direction, amount: amount,
                                  needsReview: false, possibleDuplicate: false)
            let extra = item.creditEntry(for: .card, since: since)
            change.purchase = credit
            change.creditAt = since
            change.preview = .owed(credit.status(now: now, excluding: row, adding: extra).owed)
            return change
        }
        if case .asset(let cardID) = draft.card {
            let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == cardID })
            guard let card = try context.fetch(query).first else { throw AssetError.missing }
            if !card.selectableForEntry {
                guard let row, row.card === card, row.amount == amount, row.direction == draft.direction.rawValue
                else { throw AssetError.missing }
                change.card = card
                change.enteredAt = row.enteredAt
                change.delta = row.cardDelta
                return change
            }
            change.card = card
        }
        let rows = try peers(amount, in: context)
        let entry = DuplicateRule.Manual(draft.date, creditID: change.moveCreditID)
        let result = matches(amount, direction: draft.direction.rawValue, in: rows, excluding: row, adding: entry)
        let decided = Array(zip(result.notices, result.decisions))
        let duplicates = Dictionary(uniqueKeysWithValues: decided.map { (ObjectIdentifier($0), $1.possibleDuplicate) })
        // Matching can shift, so the newly hidden notice need not be the one paired with this entry.
        change.match = decided.first { $1.possibleDuplicate && !$0.possibleDuplicate }?.0
            ?? decided.first { $1.matchedEntry == result.manual.count }?.0
        let bank = change.card?.isAutomatic == true ? try AssetStore.bankBalance(in: context) : nil
        if let row, row.card === change.card, row.amount == amount, row.direction == draft.direction.rawValue,
           bank == nil || row.receivedAt == draft.date {
            change.enteredAt = row.enteredAt
            change.delta = row.cardDelta
            if let card = change.card { change.preview = .remaining(card.wallet(bank: bank, duplicates: duplicates).amount) }
            return change
        }
        guard let card = change.card else { return change }
        let wallet = card.wallet(bank: bank, excluding: row, duplicates: duplicates)
        let date = (row?.card === card ? row?.enteredAt : nil) ?? Date()
        let coveredAt = bank == nil ? nil : result.decisions.first { $0.coveredEntry == result.manual.count }?.receivedAt
        guard let posting = wallet.posting(amount, draft.direction, at: date, coveredAt: coveredAt)
        else { throw AssetError.invalidAmount }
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
        // Name the notice this entry will hide. One already matched still deserves a warning.
        if change.purchase == nil, let bank = change.match ?? peers.filter({
            !$0.isManual && !$0.countedByUser && (!$0.possibleDuplicate || $0.matchesEntry) &&
            $0.amount == change.amount && $0.direction == draft.direction.rawValue &&
            DuplicateRule.compatible(change.moveCreditID, $0.credit?.reminderID) &&
            abs($0.receivedAt.timeIntervalSince(draft.date)) <= DuplicateRule.manualWindow
        }).max(by: { $0.receivedAt < $1.receivedAt }) {
            warnings.append(.possibleDuplicate(NoticeSnapshot(bank)))
        }
        if let row = change.record, let old = row.card, old !== change.card, old.selectableForEntry, row.cardDelta > 0 {
            let bank = old.isAutomatic ? try AssetStore.bankBalance(in: context) : nil
            let wallet = old.wallet(bank: bank)
            if let entered = row.enteredAt,
               WalletBalance.postingDate(entered, coveredAt: old.isAutomatic ? row.coveredAt : nil) > wallet.anchor,
               row.cardDelta > wallet.amount {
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
        let row = try stage(draft, editing: id, accepting: accepting, move: nil, in: context)
        try commit(in: context)
        return row.persistentModelID
    }

    // Validate first. The caller saves the entry and any opening credit in one transaction.
    @discardableResult
    static func stage(_ draft: EntryDraft, editing id: PersistentIdentifier?, accepting: [EntryWarning],
                      move: StoredCredit?, in context: ModelContext) throws -> StoredNotice {
        var draft = draft
        draft.moveCreditID = move?.reminderID
        let change = try prepare(draft, editing: id, in: context)
        let transfer = move.flatMap { Transfer.move(for: $0.kind, direction: draft.direction) }
        if move != nil && transfer == nil { throw CreditError.move }
        let category = try resolveCategory(draft.categoryID, direction: draft.direction, in: context)
        var rows = try peers(change.amount, previous: change.record?.amount, in: context)
        let required = try warnings(draft, change: change, peers: rows, in: context)
        guard required.allSatisfy({ accepting.contains($0) }) else { throw EntryError.confirm }
        let preference = try context.fetch(FetchDescriptor<EntryPreference>()).first ?? EntryPreference()
        let row = change.record ?? StoredNotice(manualAt: draft.date)
        let oldAmount = row.amount, oldDirection = row.direction

        if change.record == nil { context.insert(row) }
        if change.purchase == nil {
            if preference.modelContext == nil { context.insert(preference) }
            preference.lastCard = change.card
        }
        if row.syncID == nil { row.syncID = UUID().uuidString }
        row.card = change.card
        if change.purchase != nil { row.coveredAt = nil }
        row.enteredAt = change.enteredAt
        row.cardDelta = change.delta
        row.receivedAt = draft.date
        row.amount = change.amount
        row.direction = draft.direction.rawValue
        row.memo = draft.content
        let now = Date()
        row.credit?.updatedAt = now
        if let move, let transfer {
            row.credit = move
            row.creditAt = now
            CreditStore.classify(row, as: transfer, on: move, category: category)
        } else if row.transferKind == nil {
            if row.credit == nil || row.credit?.kind == .card {
                row.credit = change.purchase
                row.creditAt = change.creditAt
            }
            row.categoryID = category?.id
            row.categoryName = category?.name
        }
        row.credit?.updatedAt = now
        row.isManual = true
        row.processed = true
        row.reviewReason = nil
        if let oldAmount, let oldDirection, oldAmount != change.amount || oldDirection != row.direction {
            recount(oldAmount, direction: oldDirection, in: rows)
        }
        if !rows.contains(where: { $0 === row }) { rows.append(row) }
        recount(change.amount, direction: draft.direction.rawValue, in: rows)
        return row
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

    static func resolveCategory(_ id: String?, direction: Direction?, in context: ModelContext) throws -> SpendingCategory? {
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
        for credit in try context.fetch(FetchDescriptor<StoredCredit>()) where credit.spendingCategoryID == id {
            credit.spendingCategoryID = nil
        }
        try CategoryRuleStore.deletingCategory(id, in: context)
        context.delete(own)
        try commit(in: context)
    }

    static func commit(in context: ModelContext) throws {
        do {
            try NoticeStore.save(context)
            CreditStore.changed(in: context, source: NoticeStore.didChange)
        } catch {
            context.rollback()
            throw AssetError.save
        }
    }
}
