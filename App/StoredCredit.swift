import CashCore
import Foundation
import SwiftData

@Model
final class StoredCredit {
    @Relationship(deleteRule: .nullify, inverse: \StoredNotice.credit) var entries: [StoredNotice]?
    var reminderID: String
    var rawKind: String
    var name: String
    var typed: Int64 = 0
    var billed: Int64?
    var typedAt: Date
    var createdAt: Date
    var updatedAt: Date
    var dueDateKey: Int?
    var dueDay: Int?
    var statementDay: Int?
    var settledStatement: Int?
    var limit: Int64?
    var installment: Int64?
    var planData: Data?
    var paymentsAreSpending = false
    var spendingCategoryID: String?
    var note = ""
    var remindersOn = true
    var reminderDays: [Int] = []
    var hour = 9
    var minute = 0
    var colorIndex: Int

    init(kind: CreditKind, name: String, colorIndex: Int, now: Date) {
        reminderID = UUID().uuidString
        rawKind = kind.rawValue
        self.name = name
        self.colorIndex = colorIndex
        createdAt = now
        typedAt = now
        updatedAt = now
    }

    var kind: CreditKind { CreditKind(rawValue: rawKind) ?? .loan }

    var dueDate: Date? {
        dueDateKey.flatMap { Credit.date(forDay: $0, calendar: LedgerFormat.calendar) }
    }

    var schedule: CreditSchedule {
        if let dueDay { return .monthly(dueDay: dueDay, statementDay: statementDay) }
        if let dueDate { return .once(dueDate) }
        return .none
    }

    var terms: CreditTerms {
        CreditTerms(kind: kind, schedule: schedule, installment: installment, firstDue: dueDay == nil ? nil : dueDate)
    }

    func status(now: Date, excluding row: StoredNotice? = nil, adding extra: CreditEntry? = nil,
                ignoringSettlement: Bool = false) -> CreditStatus {
        var movements = (entries ?? []).compactMap { entry -> CreditEntry? in
            guard entry !== row else { return nil }
            // A bank notice can take over a typed payment made after the last balance correction.
            let since = entry.creditAt ?? entry.receivedAt
            return NoticeSnapshot(entry).ledgerItem.creditEntry(for: kind, since: since, isOpening: entry.isCreditOpening)
        }
        if let extra { movements.append(extra) }
        return Credit.status(typed: typed, typedAt: typedAt, billed: billed, createdAt: createdAt, terms: terms,
                             entries: movements, settledStatement: ignoringSettlement ? nil : settledStatement,
                             now: now, calendar: LedgerFormat.calendar)
    }
}

@Model
final class DailyTotal {
    @Attribute(.unique) var day: Date
    var assets: Int64
    var debts: Int64
    var lent: Int64
    var overpaid: Int64 = 0

    init(day: Date, totals: CreditTotals) {
        self.day = day
        assets = totals.assets
        debts = totals.debts
        lent = totals.lent
        overpaid = totals.overpaid
    }

    // Run only after a successful save. A history write must never undo that save.
    @MainActor static func record(in context: ModelContext, now: Date = Date()) {
        let day = LedgerFormat.vietnamCalendar.startOfDay(for: now)
        do {
            let assets = try AssetStore.load(in: context)
            try AssetPerformanceStore.record(assets, day: day, in: context)
            if !assets.contains(where: \.hasUnpricedHolding) {
                try update(assets, day: day, in: context)
            }
            if context.hasChanges { try AfterSave.saveOnly(context) }
        } catch {
            context.rollback()
        }
    }

    @MainActor private static func update(_ assets: [AssetSnapshot], day: Date, in context: ModelContext) throws {
        let totals = try CreditStore.totals(assets: assets, in: context)
        let query = FetchDescriptor<DailyTotal>(predicate: #Predicate { $0.day == day })
        if let row = try context.fetch(query).first {
            guard row.assets != totals.assets || row.debts != totals.debts || row.lent != totals.lent ||
                    row.overpaid != totals.overpaid else { return }
            row.assets = totals.assets
            row.debts = totals.debts
            row.lent = totals.lent
            row.overpaid = totals.overpaid
        } else {
            context.insert(DailyTotal(day: day, totals: totals))
        }
    }
}
