import CashCore
import Foundation
import SwiftData

@Model
final class StoredIgnoredGap {
    var key = ""
    var entryID: String?

    init(_ key: String, entryID: String? = nil) {
        self.key = key
        self.entryID = entryID
    }
}

struct MissingNotice: Identifiable, Equatable {
    let id: String
    let previousID: PersistentIdentifier
    let nextID: PersistentIdentifier
    let difference: Int64
    let date: Date
}

@MainActor
enum MissingNoticeStore {
    private static func signed(_ row: StoredNotice) -> Int64? {
        guard let amount = row.amount, amount > 0,
              let direction = row.direction.flatMap(Direction.init(rawValue:)) else { return nil }
        return direction == .incoming ? amount : -amount
    }

    static func gaps(in context: ModelContext) throws -> [MissingNotice] {
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.reviewReason == nil
        })
        let rows = try context.fetch(query)
        let manual = rows.filter { $0.isManual && !$0.possibleDuplicate && $0.card?.isAutomatic == true }
        let ids = Set(manual.compactMap(\.syncID))
        let ignored = try context.fetch(FetchDescriptor<StoredIgnoredGap>()).filter {
            $0.entryID.map(ids.contains) ?? true
        }
        let keys = Set(ignored.map(\.key))
        var readings: [String: [MissingNotices.Reading]] = [:]
        var byID: [String: StoredNotice] = [:]
        // Legacy rows may still be waiting for Sheet sync to assign their first syncID.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for row in rows where !row.isManual && row.source == BankSource.techcombank.rawValue {
            guard let account = row.accountLast4, let balance = row.balance, let amount = signed(row) else { continue }
            let id = try encoder.encode(row.persistentModelID).base64EncodedString()
            byID[id] = row
            readings[account, default: []].append(.init(id: id, date: row.receivedAt, amount: amount,
                                                        balance: balance, isRepeat: row.possibleDuplicate && !row.matchesEntry))
        }
        var result: [MissingNotice] = []
        for (account, group) in readings {
            let entries: [MissingNotices.Entry] = manual.compactMap { row in
                guard row.accountLast4 == nil || row.accountLast4 == account, let amount = signed(row) else { return nil }
                return .init(date: row.receivedAt, amount: amount)
            }
            for gap in MissingNotices.gaps(account: account, readings: group, manual: entries, ignored: keys) {
                guard let first = byID[gap.previousID], let last = byID[gap.nextID] else { continue }
                let date = first.receivedAt.addingTimeInterval(last.receivedAt.timeIntervalSince(first.receivedAt) / 2)
                result.append(MissingNotice(id: gap.key, previousID: first.persistentModelID,
                                            nextID: last.persistentModelID, difference: gap.difference, date: date))
            }
        }
        return result.sorted { $0.date > $1.date }
    }

    static func ignore(_ gap: MissingNotice, in context: ModelContext) throws {
        guard try gaps(in: context).contains(gap) else { return }
        try AfterSave.begin(in: context)
        context.insert(StoredIgnoredGap(gap.id))
        try AfterSave.commit(in: context)
    }

    @discardableResult
    static func record(_ gap: MissingNotice, in context: ModelContext) throws -> PersistentIdentifier {
        guard try gaps(in: context).contains(gap) else { throw EntryError.unavailable }
        guard gap.difference.magnitude <= UInt64(Portfolio.maximumAmount) else { throw EntryError.amount }
        let first = try EntryStore.record(gap.previousID, in: context)
        let last = try EntryStore.record(gap.nextID, in: context)
        guard let card = try EntryStore.cards(in: context).first(where: { $0.isAutomatic }) else { throw AssetError.missing }
        let id = card.id
        let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == id })
        guard let asset = try context.fetch(query).first else { throw AssetError.missing }
        let row = StoredNotice(manualAt: gap.date)
        row.direction = (gap.difference < 0 ? Direction.outgoing : .incoming).rawValue
        row.amount = abs(gap.difference)
        row.memo = "Bổ sung giao dịch thiếu"
        row.accountLast4 = first.accountLast4
        try AfterSave.begin(in: context)
        context.insert(row)
        // History only. No posting or matching against either of the known bank readings.
        row.isHistoryOnly = true
        row.card = asset
        if gap.date == first.receivedAt || gap.date == last.receivedAt {
            // Identical timestamps have no interior date for CashCore to find.
            context.insert(StoredIgnoredGap(gap.id, entryID: row.syncID))
        }
        try AfterSave.commit(in: context)
        return row.persistentModelID
    }
}
