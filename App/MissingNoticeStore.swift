import CashCore
import Foundation
import SwiftData

extension LedgerRow where ID == PersistentIdentifier {
    @MainActor
    func isHistoryOnly(in context: ModelContext) throws -> Bool {
        try EntryStore.record(id, in: context).isHistoryOnly
    }
}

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
    static func migrateIDs(in context: ModelContext) throws {
        let missing = FetchDescriptor<StoredNotice>(predicate: #Predicate { $0.syncID == nil })
        for row in try context.fetch(missing) { row.syncID = UUID().uuidString }

        // 1.5 used sorted JSON PersistentIdentifiers encoded as base64 in two length-prefixed components.
        let gaps = try context.fetch(FetchDescriptor<StoredIgnoredGap>()).filter { $0.key.contains(":ey") }
        guard !gaps.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var replacements = [String: String]()
        for row in try context.fetch(FetchDescriptor<StoredNotice>()) {
            let old = try encoder.encode(row.persistentModelID).base64EncodedString()
            replacements[old] = row.syncID
        }
        for gap in gaps {
            var bytes = gap.key.utf8[...]
            var fields = [String]()
            for _ in 0..<3 {
                guard let colon = bytes.firstIndex(of: 58),
                      let size = Int(String(decoding: bytes[..<colon], as: UTF8.self)), size >= 0 else { break }
                bytes = bytes[bytes.index(after: colon)...]
                guard bytes.count >= size else { break }
                fields.append(String(decoding: bytes.prefix(size), as: UTF8.self))
                bytes = bytes.dropFirst(size)
            }
            guard fields.count == 3, bytes.isEmpty else { continue }
            for i in 1...2 { fields[i] = replacements[fields[i]] ?? fields[i] }
            let key = fields.map { "\($0.utf8.count):\($0)" }.joined()
            if gap.key != key { gap.key = key }
        }
    }

    private static func signed(_ row: StoredNotice) -> Int64? {
        guard let amount = row.amount, amount > 0,
              let direction = row.direction.flatMap(Direction.init(rawValue:)) else { return nil }
        let delta = direction == .incoming ? amount : -amount
        return row.isManual && row.otherCard?.isAutomatic == true ? -delta : delta
    }

    static func gaps(in context: ModelContext) throws -> [MissingNotice] {
        let query = FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.processed && $0.reviewReason == nil
        })
        let rows = try context.fetch(query)
        let manual = rows.filter { row in
            row.isManual && !row.possibleDuplicate && row.coveredAt == nil &&
                (row.card?.isAutomatic == true || row.otherCard?.isAutomatic == true)
        }
        let ignored = try context.fetch(FetchDescriptor<StoredIgnoredGap>())
        let keys = Set(ignored.filter { $0.entryID == nil }.map(\.key))
        let corrections = Dictionary(grouping: ignored, by: \.key)
        func isCorrected(_ gap: MissingNotices.Gap, account: String, date: Date) -> Bool {
            guard let references = corrections[gap.key] else { return false }
            return manual.contains { row in
                guard row.isHistoryOnly, row.accountLast4 == account, row.receivedAt == date,
                      signed(row) == gap.difference, let id = row.syncID else { return false }
                return references.contains { $0.entryID == id }
            }
        }
        var readings: [String: [MissingNotices.Reading]] = [:]
        var byID: [String: StoredNotice] = [:]
        for row in rows where !row.isManual && row.source == BankSource.techcombank.rawValue {
            guard let account = row.accountLast4, let balance = row.balance, let amount = signed(row) else { continue }
            guard let id = row.syncID, byID[id] == nil else { throw SyncError.invalidRecord }
            byID[id] = row
            readings[account, default: []].append(.init(id: id, date: row.receivedAt, amount: amount,
                                                        balance: balance, isRepeat: row.possibleDuplicate && !row.matchesEntry))
        }
        var result: [MissingNotice] = []
        let assigned = owners(of: manual, readings: readings, dates: byID.mapValues(\.receivedAt))
        for (account, group) in readings {
            let entries: [MissingNotices.Entry] = manual.compactMap { row in
                let owner = row.accountLast4 ?? row.syncID.flatMap { assigned[$0] }
                guard owner == nil || owner == account, let amount = signed(row) else { return nil }
                return .init(date: row.receivedAt, amount: amount)
            }
            for gap in MissingNotices.gaps(account: account, readings: group, manual: entries, ignored: keys) {
                guard let first = byID[gap.previousID], let last = byID[gap.nextID] else { continue }
                let date = first.receivedAt.addingTimeInterval(last.receivedAt.timeIntervalSince(first.receivedAt) / 2)
                if isCorrected(gap, account: account, date: date) { continue }
                result.append(MissingNotice(id: gap.key, previousID: first.persistentModelID,
                                            nextID: last.persistentModelID, difference: gap.difference, date: date))
            }
        }
        return result.sorted { $0.date > $1.date }
    }

    /// An entry typed without an account explains a gap in only one of several accounts.
    private static func owners(of manual: [StoredNotice], readings: [String: [MissingNotices.Reading]],
                               dates: [String: Date]) -> [String: String] {
        guard readings.count > 1 else { return [:] }
        var open: [(account: String, gap: MissingNotices.Gap)] = []
        for account in readings.keys.sorted() {
            let entries: [MissingNotices.Entry] = manual.compactMap { row in
                guard row.accountLast4 == account, let amount = signed(row) else { return nil }
                return .init(date: row.receivedAt, amount: amount)
            }
            for gap in MissingNotices.gaps(account: account, readings: readings[account] ?? [], manual: entries) {
                open.append((account, gap))
            }
        }
        var result: [String: String] = [:]
        for row in manual.sorted(by: { $0.receivedAt < $1.receivedAt }) where row.accountLast4 == nil {
            guard let id = row.syncID, let amount = signed(row),
                  let index = open.firstIndex(where: { item in
                      guard let a = dates[item.gap.previousID], let b = dates[item.gap.nextID] else { return false }
                      return item.gap.difference == amount && min(a, b) < row.receivedAt && row.receivedAt < max(a, b)
                  }) else { continue }
            result[id] = open.remove(at: index).account
        }
        return result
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
        row.syncID = try EntryStore.availableID(EntryStore.stableID("gap\n" + gap.id), in: context)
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
