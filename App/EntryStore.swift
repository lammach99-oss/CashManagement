import CashCore
import CryptoKit
import Foundation
import SwiftData

typealias EntryDraft = LedgerDraft<PersistentIdentifier>
typealias CardChoice = EntryDraft.Card

enum EntryWarning: Equatable {
    case possibleDuplicate(NoticeSnapshot)
    /// The edited entry was held as a duplicate. Its new values make it count again.
    case released
    case notEnough(card: String, balance: Int64)

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.possibleDuplicate(a), .possibleDuplicate(b)):
            return a.possibleDuplicate == b.possibleDuplicate && a.isSameEntry(as: b)
        case let (.notEnough(card, balance), .notEnough(otherCard, otherBalance)):
            return card == otherCard && balance == otherBalance
        case (.released, .released):
            return true
        default:
            return false
        }
    }
}

enum EntryError: LocalizedError {
    case amount, insufficient, invalidDate, unavailable, category, categoryName, confirm
    case duplicateReceipt(NoticeSnapshot)

    var errorDescription: String? {
        switch self {
        case .amount: return "Hãy nhập số tiền từ 1 đến \(LedgerFormat.unsignedAmount(Portfolio.maximumAmount))."
        case .insufficient: return "Thẻ nguồn không đủ tiền để chuyển."
        case .invalidDate: return "Ngày giao dịch không được ở tương lai."
        case .unavailable: return "Không thể sửa giao dịch này."
        case .category: return "Danh mục không phù hợp. Hãy chọn lại."
        case .categoryName: return "Hãy nhập tên danh mục mới, không trùng tên đã có."
        case .confirm: return "Hãy xác nhận cảnh báo trước khi lưu."
        case .duplicateReceipt: return "Đã ghi mã giao dịch này."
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

typealias Money = Posting<PersistentIdentifier>

@MainActor
struct PostingSession {
    private var records: [PersistentIdentifier: StoredNotice]
    private let assets: [PersistentIdentifier: StoredAsset]
    let credits: [String: StoredCredit]
    private let original: Money
    private let edited: PersistentIdentifier?
    private(set) var result: Money

    init(in context: ModelContext, including record: StoredNotice? = nil, previewing draft: EntryDraft? = nil,
         removedCredits: [String: Money.Link] = [:]) throws {
        edited = record?.persistentModelID
        let cards = try context.fetch(FetchDescriptor<StoredAsset>())
        let loans = try context.fetch(FetchDescriptor<StoredCredit>())
        assets = Dictionary(uniqueKeysWithValues: cards.map { ($0.persistentModelID, $0) })
        credits = Dictionary(uniqueKeysWithValues: loans.map { ($0.reminderID, $0) })
        if let draft, let amount = draft.amount, !context.hasChanges {
            // Matching can reshuffle both whole amount groups. The sync key also affects their order.
            let previous = record?.amount ?? amount
            let key = draft.syncID
            var notices = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
                $0.amount == amount || $0.amount == previous || $0.syncID == key
            }))
            // Posting reads the old and proposed source wallets (both sides of past moves),
            // or the proposed credit balance. A move never checks the target's balance.
            var wallets = [record?.card].compactMap { $0 }
            switch draft.card {
            case .asset(let id):
                if let card = assets[id], card !== record?.card { wallets.append(card) }
            case .credit(let id):
                notices += loans.first { $0.persistentModelID == id }?.entries ?? []
            case .none: break
            }
            for wallet in wallets {
                notices += wallet.entries ?? []
                notices += wallet.otherEntries ?? []
            }
            if wallets.contains(where: { $0.role == .automatic }) {
                notices += try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.balance != nil }))
            }
            records = Dictionary(notices.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { first, _ in first })
        } else {
            let notices = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
                $0.processed && $0.reviewReason == nil
            }))
            records = Dictionary(uniqueKeysWithValues: notices.map { ($0.persistentModelID, $0) })
        }
        var rows = records.values.compactMap(\.postingRow)
        if !removedCredits.isEmpty {
            for i in rows.indices {
                guard let id = rows[i].syncID, let link = removedCredits[id] else { continue }
                rows[i].creditID = link.id
                rows[i].creditKind = link.kind
            }
        }
        original = Money(rows: rows, cards: cards.map(\.postingCard),
                         creditBalances: credits.mapValues { (typed: $0.typed, date: $0.typedAt) },
                         confirmedSender: NoticeStore.senderLookup())
        result = original
        if let record { records[record.persistentModelID] = record }
    }

    func suggestions(for id: PersistentIdentifier) -> [NoticeSnapshot] {
        result.suggestions(for: id).compactMap { records[$0].map(NoticeSnapshot.init) }
    }

    var warnings: [EntryWarning] {
        result.warnings.compactMap { warning in
            switch warning {
            case .duplicate(let id) where id == edited:
                return .released
            case .duplicate(let id):
                guard let record = records[id], let posted = result.rows[id] else { return nil }
                // A fallback match can leave both payments counted. Describe the actual proposed outcome.
                var notice = NoticeSnapshot(record)
                notice.possibleDuplicate = posted.possibleDuplicate
                return .possibleDuplicate(notice)
            case .notEnough(let id, let amount):
                return assets[id].map { .notEnough(card: $0.name, balance: amount) }
            }
        }
    }

    // Linking one payment can also free a different copy of the same amount.
    var releasesHold: Bool {
        result.rows.values.contains { row in original.rows[row.id].map(row.releasesHold(from:)) ?? false }
    }

    var holdsAnother: Bool {
        result.rows.values.contains { $0.possibleDuplicate && original.rows[$0.id]?.possibleDuplicate == false }
    }

    mutating func propose(_ change: Money.Change, including notices: [StoredNotice] = []) throws {
        for record in notices { records[record.persistentModelID] = record }
        do {
            try result.apply(change, now: Date())
        } catch Money.Failure.invalidMove { throw CreditError.move }
        catch Money.Failure.invalidAmount { throw AssetError.invalidAmount }
        catch Money.Failure.insufficientFunds { throw EntryError.insufficient }
        catch Money.Failure.unavailable { throw AssetError.missing }
    }

    func apply(in context: ModelContext) {
        let now = Date()
        for (id, value) in result.rows where value != original.rows[id] {
            guard let row = records[id] else { continue }
            if row.modelContext == nil { context.insert(row) }
            let old = original.rows[id]
            let credit = value.creditID.flatMap { credits[$0] }
            if old?.creditID != value.creditID || old?.possibleDuplicate != value.possibleDuplicate ||
                old?.date != value.date || old?.amount != value.amount || old?.direction != value.direction {
                row.credit?.updatedAt = now
                credit?.updatedAt = now
            }
            row.syncID = value.syncID
            row.receivedAt = value.date
            row.amount = value.amount
            row.direction = value.direction.rawValue
            row.processed = true
            row.reviewReason = nil
            row.isManual = value.notice == nil
            row.isHistoryOnly = value.isHistoryOnly
            row.balance = value.balance
            row.accountLast4 = value.account
            row.arrivedAt = value.arrivedAt
            row.repeatGroup = value.group
            row.countedByUser = value.countedByUser
            row.matchesEntry = value.matchesEntry
            row.possibleDuplicate = value.possibleDuplicate
            row.categoryID = value.categoryID
            row.categoryName = value.categoryName
            if row.credit !== credit { row.credit = credit }
            row.isDetachedCardEntry = value.isDetachedCardEntry
            row.creditAt = value.creditAt
            row.isCreditOpening = value.isOpening
            row.transferKind = value.transfer?.rawValue
            if row.card?.persistentModelID != value.card { row.card = value.card.flatMap { assets[$0] } }
            row.enteredAt = value.enteredAt
            row.coveredAt = value.coveredAt
            row.cardDelta = value.delta
            if row.otherCard?.persistentModelID != value.otherCard {
                row.otherCard = value.otherCard.flatMap { assets[$0] }
            }
            row.otherEnteredAt = value.otherEnteredAt
            row.joinID = value.joinID
        }
    }

    static func stage(_ change: Money.Change, in context: ModelContext, including row: StoredNotice? = nil) throws {
        var session = try Self(in: context, including: row)
        try session.propose(change)
        session.apply(in: context)
    }
}

@MainActor
enum EntryStore {
    static func stableID(_ seed: String) -> String {
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])).uuidString
    }

    private static func checkReceipt(key: String, marker: String, in context: ModelContext) throws {
        // Re-creating a deleted item can assign a fresh sync ID. Keep the visible reference as a fallback.
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.isManual || $0.syncID == key })
        if let row = try context.fetch(query).first(where: {
            $0.syncID == key || $0.memo?.hasSuffix(marker) == true
        }) {
            throw EntryError.duplicateReceipt(NoticeSnapshot(row))
        }
    }

    static func availableID(_ key: String, in context: ModelContext) throws -> String {
        let deleted = FetchDescriptor<PendingSheetDeletion>(predicate: #Predicate { $0.syncID == key })
        let existing = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.syncID == key })
        let reused = try context.fetchCount(deleted) > 0 || context.fetchCount(existing) > 0
        return reused ? UUID().uuidString : key
    }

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
        let cash = choices.first { $0.role == .cash }
        return EntryDraft(card: cash.map { .asset($0.id) } ?? .none)
    }

    private static func choice(for card: StoredAsset?, among choices: [AssetSnapshot]) -> CardChoice {
        guard let id = card?.persistentModelID, choices.contains(where: { $0.id == id }) else { return .none }
        return .asset(id)
    }

    static func record(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredNotice {
        guard let row = try NoticeSnapshotQueries.fetchRecord(id: id, in: context) else { throw EntryError.unavailable }
        return row
    }

    private static func editable(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredNotice {
        let row = try record(id, in: context)
        guard row.isManual || !row.processed || row.reviewReason != nil else { throw EntryError.unavailable }
        return row
    }

    static let receiptPrefix = "Mã giao dịch: #"

    static func wallet(_ role: WalletRole, in context: ModelContext) throws -> CardChoice {
        let wallets = try context.fetch(FetchDescriptor<StoredAsset>()).filter { $0.role == role && $0.selectableForEntry }
        return wallets.count == 1 ? .asset(wallets[0].persistentModelID) : .none
    }

    // The displayed update time may be a later debit. Only a balance reading covers a receipt or notice.
    static func coveredCards(_ draft: EntryDraft, in context: ModelContext) throws -> [String] {
        if case .credit(let id) = draft.card {
            let card = try CreditStore.find(id, in: context)
            return draft.date <= card.typedAt ? [card.name] : []
        }
        var ids = [PersistentIdentifier]()
        if case .asset(let id) = draft.card { ids.append(id) }
        if let target = draft.targetCardID { ids.append(target) }
        return try ids.compactMap { id in
            let card = try AssetStore.find(id, in: context)
            let bank = card.role == .automatic ? try AssetStore.bankBalance(in: context) : nil
            let anchor = WalletBalance(updatedAt: card.updatedAt, bank: bank, entries: []).anchor
            return draft.date <= anchor ? card.name : nil
        }
    }

    private static func postsAtPayment(_ row: StoredNotice) -> Bool {
        row.source != "manual" || row.memo?.contains(receiptPrefix) == true ||
            [row.enteredAt, row.otherEnteredAt, row.creditAt].contains(row.receivedAt)
    }

    static func draft(for id: PersistentIdentifier, in context: ModelContext) throws -> EntryDraft {
        let record = try editable(id, in: context)
        let row = NoticeSnapshot(record)
        var fallback: CardChoice = .none
        if !row.isManual, let role = record.input?.source.profile.wallet {
            fallback = try wallet(role, in: context)
        }
        return row.draft(defaultCard: fallback, syncID: UUID().uuidString)
    }

    private static func prepare(_ draft: EntryDraft, editing id: PersistentIdentifier?,
                                move: StoredCredit? = nil, preview: Bool = false, receipt: Bool = false,
                                in context: ModelContext) throws -> (StoredNotice, PostingSession) {
        guard let amount = draft.amount, (1...Portfolio.maximumAmount).contains(amount) else { throw EntryError.amount }
        guard draft.date <= Date() else { throw EntryError.invalidDate }
        let row = try id.map { try editable($0, in: context) } ?? StoredNotice(manualAt: draft.date)
        var session = try PostingSession(in: context, including: row, previewing: preview ? draft : nil)
        var value = Money.Row(id: row.persistentModelID, date: draft.date, amount: amount, direction: draft.direction)
        // A draft can be submitted more than once, even after an undo.
        let key = draft.syncID
        if id != nil {
            value.syncID = row.syncID ?? key
        } else {
            value.syncID = try availableID(key, in: context)
        }
        value.arrivedAt = row.arrivedAt
        value.balance = row.balance
        value.account = row.accountLast4
        value.otherCard = draft.targetCardID
        value.isOpening = draft.isCreditOpening
        let category = try resolveCategory(draft.targetCardID == nil ? draft.categoryID : nil,
                                           direction: draft.direction, in: context)
        value.categoryID = category?.id
        value.categoryName = category?.name
        switch draft.card {
        case .none: break
        case .asset(let card): value.card = card
        case .credit(let id):
            let credit = try CreditStore.find(id, in: context)
            value.creditID = credit.reminderID
            value.creditKind = credit.kind
        }
        let payment = (move?.reminderID ?? draft.moveCreditID).map { key in
            let credit = move ?? session.credits[key]
            // The opening preview runs before its credit exists.
            return Money.Link(key, kind: credit?.kind ?? (draft.direction == .outgoing ? .lent : .loan),
                              spending: credit?.paymentsAreSpending ?? false, category: category)
        }
        try session.propose(.entry(value, payment: payment, atPayment: receipt || (id != nil && postsAtPayment(row))))
        return (row, session)
    }

    static func preview(_ draft: EntryDraft, editing id: PersistentIdentifier?, receipt: Bool = false,
                        in context: ModelContext) throws -> WalletPreview? {
        try prepare(draft, editing: id, preview: true, receipt: receipt, in: context).1.result.preview
    }

    static func warnings(for draft: EntryDraft, editing id: PersistentIdentifier?, receipt: Bool = false,
                         in context: ModelContext) throws -> [EntryWarning] {
        try prepare(draft, editing: id, receipt: receipt, in: context).1.warnings
    }

    @discardableResult
    static func save(_ draft: EntryDraft, editing id: PersistentIdentifier?, accepting: [EntryWarning],
                     receiptMarker: String? = nil, in context: ModelContext) throws -> PersistentIdentifier {
        var draft = draft
        if let marker = receiptMarker {
            try ScreenCapture.requireAvailable()
            try checkReceipt(key: draft.syncID, marker: marker, in: context)
            draft.content = [draft.content, marker].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        try AfterSave.begin(in: context)
        let row = try stage(draft, editing: id, accepting: accepting, move: nil, receipt: receiptMarker != nil, in: context)
        if context.hasChanges { try AfterSave.commit(in: context) }
        return row.persistentModelID
    }

    @discardableResult
    static func stage(_ draft: EntryDraft, editing id: PersistentIdentifier?, accepting: [EntryWarning],
                      move: StoredCredit?, receipt: Bool = false, in context: ModelContext) throws -> StoredNotice {
        guard move != nil || draft.moveCreditID == nil else { throw CreditError.move }
        let (row, session) = try prepare(draft, editing: id, move: move, receipt: receipt, in: context)
        guard session.warnings.allSatisfy({ accepting.contains($0) }) else { throw EntryError.confirm }
        if id != nil, NoticeSnapshot(row).isUnchanged(by: draft) { return row }
        let preference = try context.fetch(FetchDescriptor<EntryPreference>()).first ?? EntryPreference()
        session.apply(in: context)
        row.memo = draft.content
        row.credit?.updatedAt = Date()
        if case .credit = draft.card { return row }
        if preference.modelContext == nil { context.insert(preference) }
        preference.lastCard = row.card
        return row
    }

    static func countDuplicate(id: PersistentIdentifier, counted: Bool = true, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        var session = try PostingSession(in: context)
        try session.propose(.count(id, counted))
        guard let proposed = session.result.rows[id] else { throw EntryError.unavailable }
        // Another copy may take this one's place. Then the undo did what was asked.
        if !counted, !session.holdsAnother, let blocker = proposed.duplicateBlocker { throw blocker }
        session.apply(in: context)
        try AfterSave.commit(in: context)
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

    static func wouldCountAfterCategory(_ categoryID: String?, id: PersistentIdentifier,
                                        in context: ModelContext) throws -> Bool {
        let row = try record(id, in: context)
        guard row.possibleDuplicate, !row.isManual, row.source == BankSource.momo.rawValue,
              row.direction == Direction.outgoing.rawValue, categoryID != nil else { return false }
        _ = try resolveCategory(categoryID, direction: .outgoing, in: context)
        return try PostingSession(in: context).result.wouldCountAfterCategory(categoryID, id: id, now: Date())
    }

    static func setCategory(_ categoryID: String?, id: PersistentIdentifier, in context: ModelContext) throws {
        let row = try record(id, in: context)
        guard row.transferKind != Transfer.betweenCards.rawValue else { throw EntryError.category }
        let direction = row.direction.flatMap(Direction.init(rawValue:))
        let value = try resolveCategory(categoryID, direction: direction, in: context)
        try AfterSave.begin(in: context)
        try AfterSave.attempt(in: context) {
            if var posting = row.postingRow, posting.categoryFromRule {
                posting.categoryFromRule = false
                row.repeatGroup = posting.group
            }
            row.categoryID = value?.id
            row.categoryName = value?.name
            if !row.isManual, row.source == BankSource.momo.rawValue, direction == .outgoing {
                try PostingSession.stage(.rebuild, in: context)
            }
            try AfterSave.commit(in: context)
        }
    }

    static func addCategory(name: String, direction: Direction, in context: ModelContext) throws -> SpendingCategory {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = try categories(direction, in: context)
        guard !name.isEmpty, name.caseInsensitiveCompare("Chưa phân loại") != .orderedSame,
              !existing.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { throw EntryError.categoryName }
        let value = SpendingCategory(id: UUID().uuidString, name: name, direction: direction, symbol: "tag")
        try AfterSave.begin(in: context)
        context.insert(StoredCategory(value))
        try AfterSave.commit(in: context)
        return value
    }

    static func deleteCategory(id: String, in context: ModelContext) throws {
        let query = FetchDescriptor<StoredCategory>(predicate: #Predicate { $0.key == id })
        guard let own = try context.fetch(query).first else { throw EntryError.category }
        try AfterSave.begin(in: context)
        try AfterSave.attempt(in: context) {
            for row in try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.categoryID == id })) {
                row.categoryID = nil
                row.categoryName = nil
            }
            for credit in try context.fetch(FetchDescriptor<StoredCredit>()) where credit.spendingCategoryID == id {
                credit.spendingCategoryID = nil
            }
            try CategoryRuleStore.deletingCategory(id, in: context)
            context.delete(own)
            try AfterSave.commit(in: context)
        }
    }
}
