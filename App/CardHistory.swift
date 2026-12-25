import CashCore
import Foundation
import SwiftData

@MainActor
struct CardHistory {
    let entries: [StoredNotice]
    let hasMore: Bool
    let month: PeriodTotals

    static func load(_ card: PersistentIdentifier, limit: Int, now: Date, calendar: Calendar,
                     in context: ModelContext) throws -> CardHistory {
        let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == card })
        guard let asset = try context.fetch(query).first, !asset.isDeleted else { throw AssetError.missing }
        let automatic = asset.isAutomatic
        func belongs(_ row: StoredNotice) -> Bool {
            if row.otherCard?.persistentModelID == card { return true }
            return CardHistoryRules.includes(card: card, automatic: automatic, wallet: row.card?.persistentModelID,
                                      source: BankSource(rawValue: row.source), credit: row.credit?.kind,
                                      transfer: row.transferKind.flatMap(Transfer.init(rawValue:)))
        }

        // Keep optional relationships out of predicates. Later-dated rows belong on the page,
        // and Ledger.summary applies the other month boundary using the caller's calendar.
        let start = Ledger.month(of: now, calendar: calendar)
        let recent = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.receivedAt >= start })
        var matches = try context.fetch(recent).filter(belongs)

        // Walk older rows until we have one extra match, even for a sparsely used wallet.
        var before = start
        let batchSize = 100
        while matches.count <= max(0, limit) {
            let cutoff = before
            var older = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.receivedAt < cutoff },
                                                       sortBy: [SortDescriptor(\.receivedAt, order: .reverse)])
            older.fetchLimit = batchSize + 1
            var batch = try context.fetch(older)
            guard batch.count > batchSize, let next = batch.popLast(), let boundary = batch.last?.receivedAt else {
                matches.append(contentsOf: batch.filter(belongs))
                break
            }

            // A split timestamp needs the entire group for the persistent ID tie-breaker.
            // A strict date cursor then skips exactly the rows we already considered.
            if next.receivedAt == boundary {
                batch.removeAll { $0.receivedAt == boundary }
                let tied = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.receivedAt == boundary })
                batch.append(contentsOf: try context.fetch(tied))
            }
            matches.append(contentsOf: batch.filter(belongs))
            before = boundary
        }
        let page = CardHistoryRules.page(matches, limit: limit, now: now, calendar: calendar) {
            NoticeSnapshot($0).ledgerItem
        }
        return CardHistory(entries: page.entries, hasMore: page.hasMore, month: page.month)
    }
}
