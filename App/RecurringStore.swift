import CashCore
import Foundation
import SwiftData

struct RecurringDraft {
    var entry = EntryDraft()
    var day = 1
    var everyMonths = 1
    var start = Date()
    var end: Date?
}

struct RecurringSnapshot: Identifiable {
    let id: String
    let draft: RecurringDraft
    let nextDue: Date?
    let waitingCount: Int
}

struct RecurringID: Hashable {
    let key: String
    let dayKey: Int
}

struct RecurringOccurrence: Identifiable {
    let id: RecurringID
    let entry: EntryDraft
    let paymentCardName: String?
    // The linked card still exists but no longer takes payments.
    let lostCard: Bool

    // A deleted card and an intentional “Chỉ ghi lại” both leave no link.
    var needsSheet: Bool { entry.amount == nil || paymentCardName == nil }

    fileprivate init(id: RecurringID, row: StoredRecurring, due: Date) {
        self.id = id
        entry = row.entry(on: due)
        switch entry.card {
        case .asset:
            paymentCardName = row.asset?.selectableForEntry == true ? row.asset?.name : nil
        case .credit:
            paymentCardName = entry.direction == .outgoing && row.credit?.kind == .card ? row.credit?.name : nil
        case .none:
            paymentCardName = nil
        }
        lostCard = entry.card != .none && paymentCardName == nil
    }
}

@Model
final class StoredRecurring {
    var key = ""
    var content = ""
    var amount: Int64?
    var direction = ""
    var categoryID: String?
    var asset: StoredAsset?
    var credit: StoredCredit?
    var day = 1
    var everyMonths = 1
    var startKey = 0
    var endKey: Int?
    var handled: [Int] = []

    init() {
        key = UUID().uuidString
    }

    func schedule(now: Date, cycles: Int, calendar: Calendar) -> RecurringRule.Schedule {
        let days = handled.compactMap { Credit.date(forDay: $0, calendar: calendar) }
        let rule = RecurringRule(day: day, everyMonths: everyMonths,
                                 start: Credit.date(forDay: startKey, calendar: calendar) ?? now,
                                 end: endKey.flatMap { Credit.date(forDay: $0, calendar: calendar) },
                                 handled: Set(days))
        return rule.schedule(now: now, hour: 8, cycles: cycles, calendar: calendar)
    }

    fileprivate func entry(on date: Date) -> EntryDraft {
        var choice = CardChoice.none
        if let asset { choice = .asset(asset.persistentModelID) }
        if let credit { choice = .credit(credit.persistentModelID) }
        return EntryDraft(direction: Direction(rawValue: direction) ?? .outgoing, amount: amount,
                          categoryID: categoryID, content: content, date: date, card: choice)
    }
}

@MainActor
enum RecurringStore {
    private static func find(_ key: String, in context: ModelContext) throws -> StoredRecurring {
        let query = FetchDescriptor<StoredRecurring>(predicate: #Predicate { $0.key == key })
        guard let row = try context.fetch(query).first else { throw EntryError.unavailable }
        return row
    }

    static func load(in context: ModelContext) throws -> [RecurringSnapshot] {
        let now = Date(), calendar = LedgerFormat.calendar
        let query = FetchDescriptor<StoredRecurring>(sortBy: [SortDescriptor(\.content)])
        return try context.fetch(query).map { row in
            let schedule = row.schedule(now: now, cycles: 0, calendar: calendar)
            let start = Credit.date(forDay: row.startKey, calendar: calendar) ?? now
            let end = row.endKey.flatMap { Credit.date(forDay: $0, calendar: calendar) }
            let draft = RecurringDraft(entry: row.entry(on: start), day: row.day,
                                       everyMonths: row.everyMonths, start: start, end: end)
            return RecurringSnapshot(id: row.key, draft: draft, nextDue: schedule.nextDue,
                                     waitingCount: schedule.open.count)
        }
    }

    @discardableResult
    static func save(_ draft: RecurringDraft, editing key: String?, in context: ModelContext) throws -> String {
        let calendar = LedgerFormat.calendar
        let start = Credit.dayKey(draft.start, calendar: calendar)
        let end = draft.end.map { Credit.dayKey($0, calendar: calendar) }
        guard (1...31).contains(draft.day), draft.everyMonths > 0, (end ?? start) >= start
        else { throw CreditError.schedule }
        let entry = draft.entry
        if let amount = entry.amount, !(1...Portfolio.maximumAmount).contains(amount) { throw EntryError.amount }
        _ = try EntryStore.resolveCategory(entry.categoryID, direction: entry.direction, in: context)
        var asset: StoredAsset?
        var credit: StoredCredit?
        switch entry.card {
        case .asset(let id):
            let query = FetchDescriptor<StoredAsset>(predicate: #Predicate { $0.persistentModelID == id })
            asset = try context.fetch(query).first
            guard asset?.selectableForEntry == true else { throw AssetError.missing }
        case .credit(let id):
            credit = try CreditStore.find(id, in: context)
            guard credit?.kind == .card else { throw CreditError.missing }
        case .none: break
        }
        let row = try key.map { try find($0, in: context) } ?? StoredRecurring()
        try AfterSave.begin(in: context)
        if row.modelContext == nil { context.insert(row) }
        row.content = entry.content
        row.direction = entry.direction.rawValue
        row.amount = entry.amount
        row.categoryID = entry.categoryID
        row.asset = asset
        row.credit = credit
        row.day = draft.day
        row.everyMonths = draft.everyMonths
        row.startKey = start
        row.endKey = end
        try AfterSave.commit(in: context)
        Task { await Reminders.shared.requestPermissionIfNeeded() }
        return row.key
    }

    static func delete(id: String, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        context.delete(try find(id, in: context))
        try AfterSave.commit(in: context)
    }

    static func deletingCard(_ card: CardChoice, in context: ModelContext) throws {
        for row in try context.fetch(FetchDescriptor<StoredRecurring>()) {
            switch card {
            case .asset(let id) where row.asset?.persistentModelID == id: row.asset = nil
            case .credit(let id) where row.credit?.persistentModelID == id: row.credit = nil
            default: break
            }
        }
    }

    static func waiting(in context: ModelContext) throws -> [RecurringOccurrence] {
        let calendar = LedgerFormat.calendar, now = Date()
        var result: [RecurringOccurrence] = []
        for row in try context.fetch(FetchDescriptor<StoredRecurring>()) {
            for due in row.schedule(now: now, cycles: 0, calendar: calendar).open {
                let id = RecurringID(key: row.key, dayKey: Credit.dayKey(due, calendar: calendar))
                result.append(RecurringOccurrence(id: id, row: row, due: due))
            }
        }
        return result.sorted { $0.id.dayKey < $1.id.dayKey }
    }

    private static func open(_ id: RecurringID, in context: ModelContext) throws -> (StoredRecurring, Date) {
        let row = try find(id.key, in: context)
        let calendar = LedgerFormat.calendar
        let dates = row.schedule(now: Date(), cycles: 0, calendar: calendar).open
        guard let due = dates.first(where: { Credit.dayKey($0, calendar: calendar) == id.dayKey })
        else { throw EntryError.unavailable }
        return (row, due)
    }

    static func occurrence(_ id: RecurringID, in context: ModelContext) throws -> RecurringOccurrence {
        let (row, due) = try open(id, in: context)
        return RecurringOccurrence(id: id, row: row, due: due)
    }

    @discardableResult
    static func record(_ id: RecurringID, entry: EntryDraft, accepting: [EntryWarning] = [],
                       in context: ModelContext) throws -> PersistentIdentifier {
        let (row, _) = try open(id, in: context)
        // The handled month and the typed entry share a single save, even from an action.
        try AfterSave.begin(in: context)
        return try AfterSave.attempt(in: context) {
            row.handled.append(id.dayKey)
            let occurrence = EntryDraft(direction: entry.direction, amount: entry.amount, categoryID: entry.categoryID,
                                        content: entry.content, date: entry.date, card: entry.card,
                                        moveCreditID: entry.moveCreditID, targetCardID: entry.targetCardID,
                                        isCreditOpening: entry.isCreditOpening,
                                        syncID: EntryStore.stableID("\(id.key)\n\(id.dayKey / 100)"))
            return try EntryStore.save(occurrence, editing: nil, accepting: accepting, in: context)
        }
    }

    static func skip(_ id: RecurringID, in context: ModelContext) throws {
        let (row, _) = try open(id, in: context)
        try AfterSave.begin(in: context)
        row.handled.append(id.dayKey)
        try AfterSave.commit(in: context)
    }
}
