import CashCore
import Foundation
import SwiftData

typealias NoticeSnapshot = LedgerRow<PersistentIdentifier>

extension LedgerRow where ID == PersistentIdentifier {
    init(_ record: StoredNotice) {
        self.init(id: record.persistentModelID, receivedAt: record.receivedAt, sourceName: record.sourceName)
        title = record.title
        subtitle = record.subtitle
        body = record.body
        processed = record.processed
        direction = record.direction.flatMap(Direction.init(rawValue:))
        amount = record.amount
        balance = record.balance
        accountLast4 = record.accountLast4
        memo = record.memo
        reviewReason = record.reviewReason
        syncID = record.syncID
        coveredAt = record.coveredAt
        repeatGroup = record.repeatGroup
        matchesEntry = record.matchesEntry
        countedByUser = record.countedByUser
        possibleDuplicate = record.possibleDuplicate
        categoryID = record.categoryID
        categoryName = record.categoryName
        isManual = record.isManual
        cardID = record.card?.persistentModelID
        cardName = record.card?.name
        otherCardID = record.otherCard?.persistentModelID
        otherCardName = record.otherCard?.name
        joinID = record.joinID
        creditID = record.credit?.persistentModelID
        creditName = record.credit?.name
        creditKind = record.credit?.kind
        isCreditOpening = record.isCreditOpening
        transfer = record.transferKind.flatMap(Transfer.init(rawValue:))
    }

    var hidesUnrecognizedNotice: Bool { hidesUnrecognizedNotice(hidingAmounts: LedgerFormat.hidesAmounts) }
    var trimmedMemo: String? { trimmedMemo(hidingAmounts: LedgerFormat.hidesAmounts) }
    var singleLineMemo: String? { singleLineMemo(hidingAmounts: LedgerFormat.hidesAmounts) }
    var rowTitle: String { rowTitle(hidingAmounts: LedgerFormat.hidesAmounts) }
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
        var query = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.persistentModelID == id })
        query.fetchLimit = 1
        return try context.fetch(query).first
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
