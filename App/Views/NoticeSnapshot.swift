import CashCore
import Foundation
import SwiftData

/// Value-type snapshot of `StoredNotice` so views and pop transitions never read a deleted model.
struct NoticeSnapshot: Identifiable, Hashable {
    let id: PersistentIdentifier
    let sourceName: String
    let title: String
    let subtitle: String
    let body: String
    let receivedAt: Date
    let processed: Bool
    let direction: Direction?
    let amount: Int64?
    let balance: Int64?
    let accountLast4: String?
    let memo: String?
    let reviewReason: String?
    let possibleDuplicate: Bool
    let categoryID: String?
    let categoryName: String?
    let isManual: Bool
    let cardID: PersistentIdentifier?
    let cardName: String?
    let otherCardID: PersistentIdentifier?
    let otherCardName: String?
    let joined: Bool
    let creditID: PersistentIdentifier?
    let creditName: String?
    let creditKind: CreditKind?
    let transfer: Transfer?

    init(_ record: StoredNotice) {
        id = record.persistentModelID
        sourceName = record.sourceName
        title = record.title
        subtitle = record.subtitle
        body = record.body
        receivedAt = record.receivedAt
        processed = record.processed
        direction = record.direction.flatMap(Direction.init(rawValue:))
        amount = record.amount
        balance = record.balance
        accountLast4 = record.accountLast4
        memo = record.memo
        reviewReason = record.reviewReason
        possibleDuplicate = record.possibleDuplicate
        categoryID = record.categoryID
        categoryName = record.categoryName
        isManual = record.isManual
        cardID = record.card?.persistentModelID
        cardName = record.card?.name
        otherCardID = record.otherCard?.persistentModelID
        otherCardName = record.otherCard?.name
        joined = record.joinID != nil
        creditID = record.credit?.persistentModelID
        creditName = record.credit?.name
        creditKind = record.credit?.kind
        transfer = record.transferKind.flatMap(Transfer.init(rawValue:))
    }

    var needsReview: Bool {
        !processed || reviewReason != nil
    }

    var needsAttention: Bool {
        needsReview || possibleDuplicate
    }

    var isParsed: Bool {
        amount != nil && direction != nil
    }

    var isCounted: Bool {
        ledgerItem.isCounted
    }

    var hidesUnrecognizedNotice: Bool {
        LedgerFormat.hidesAmounts && !isManual && (needsReview || !isParsed)
    }

    var trimmedMemo: String? {
        guard let memo else { return nil }
        if hidesUnrecognizedNotice { return nil }
        let trimmed = NoticePrivacy.text(memo, hidden: LedgerFormat.hidesAmounts, typed: isManual)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var singleLineMemo: String? {
        guard let trimmedMemo else { return nil }
        let collapsed = trimmedMemo
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    var trimmedTitle: String {
        // Hand-completed notices keep the bank title even though the memo is now typed.
        NoticePrivacy.text(title, hidden: LedgerFormat.hidesAmounts, typed: false, understood: isParsed && !needsReview)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var rowTitle: String {
        if hidesUnrecognizedNotice { return trimmedTitle }
        if let transfer {
            return creditName.map { "\(transfer.rawValue), \($0)" } ?? transfer.rawValue
        }
        if let direction, amount != nil {
            if let singleLineMemo {
                return singleLineMemo
            }
            return direction == .incoming ? "Tiền vào" : "Tiền ra"
        }
        return trimmedTitle.isEmpty ? "Thông báo chưa đọc được" : trimmedTitle
    }

    var ledgerItem: LedgerItem<PersistentIdentifier> {
        LedgerItem(
            id: id,
            date: receivedAt,
            direction: direction,
            amount: amount,
            needsReview: needsReview,
            possibleDuplicate: possibleDuplicate,
            categoryID: categoryID, transfer: transfer, creditKind: creditKind
        )
    }

    func matches(normalizedQuery: String, queryDigits: String?) -> Bool {
        if let memo = trimmedMemo,
           LedgerFormat.normalizeForSearch(memo).contains(normalizedQuery) {
            return true
        }
        if !trimmedTitle.isEmpty, LedgerFormat.normalizeForSearch(trimmedTitle).contains(normalizedQuery) {
            return true
        }
        if LedgerFormat.normalizeForSearch(sourceName).contains(normalizedQuery) {
            return true
        }
        if !LedgerFormat.hidesAmounts, let queryDigits, let amount, String(amount).contains(queryDigits) {
            return true
        }
        return false
    }
}

enum LedgerFilter: String, CaseIterable, Identifiable {
    case all
    case outgoing
    case incoming
    case needsAttention

    var id: Self { self }

    var title: String {
        switch self {
        case .all: return "Tất cả"
        case .outgoing: return "Tiền ra"
        case .incoming: return "Tiền vào"
        case .needsAttention: return "Cần xem"
        }
    }

    func includes(_ snapshot: NoticeSnapshot) -> Bool {
        switch self {
        case .all:
            return true
        case .outgoing:
            return snapshot.direction == .outgoing
        case .incoming:
            return snapshot.direction == .incoming
        case .needsAttention:
            return snapshot.needsAttention
        }
    }
}

@MainActor
enum NoticeSnapshotQueries {
    static func fetchAll(in context: ModelContext) throws -> [NoticeSnapshot] {
        let fetched = try context.fetch(FetchDescriptor<StoredNotice>(
            sortBy: [SortDescriptor(\.receivedAt, order: .reverse)]
        ))
        return fetched.map(NoticeSnapshot.init)
    }

    static func fetchRecord(id: PersistentIdentifier, in context: ModelContext) throws -> StoredNotice? {
        let all = try context.fetch(FetchDescriptor<StoredNotice>())
        return all.first { $0.persistentModelID == id }
    }

    static func delete(id: PersistentIdentifier, in context: ModelContext) throws {
        if let record = try fetchRecord(id: id, in: context) {
            try NoticeStore.delete(record, in: context)
        }
    }

    static func reprocess(id: PersistentIdentifier, in context: ModelContext) throws {
        guard let record = try fetchRecord(id: id, in: context) else {
            throw NoticeError.resultSave
        }
        try NoticeStore.process(record, in: context)
    }
}
