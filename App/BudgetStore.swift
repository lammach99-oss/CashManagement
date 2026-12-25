import CashCore
import Foundation
import SwiftData

@Model
final class StoredBudget {
    var categoryID: String?
    var limit: Int64 = 0
    var warnedMonth = 0
    var nearLimits: [Int64] = []
    var overLimits: [Int64] = []

    init(categoryID: String?) {
        self.categoryID = categoryID
    }
}

struct BudgetSnapshot: Identifiable {
    let id: PersistentIdentifier
    let category: SpendingCategory?
    let state: BudgetState
    let monthKey: Int

    var name: String { category?.name ?? "Tổng chi" }
}

@MainActor
enum BudgetStore {
    static func load(month: Date, in context: ModelContext) throws -> [BudgetSnapshot] {
        try snapshots(month: month, warningsOnly: false, in: context)
    }

    static func warnings(now: Date, in context: ModelContext) throws -> [BudgetSnapshot] {
        try snapshots(month: now, warningsOnly: true, in: context)
    }

    private static func snapshots(month: Date, warningsOnly: Bool,
                                  in context: ModelContext) throws -> [BudgetSnapshot] {
        let budgets = try context.fetch(FetchDescriptor<StoredBudget>())
        guard !budgets.isEmpty else { return [] }
        let calendar = LedgerFormat.calendar
        let start = Ledger.month(of: month, calendar: calendar)
        let end = Report.shift(start, by: 1, period: .month, calendar: calendar)
        let rows = try context.fetch(FetchDescriptor<StoredNotice>(predicate: #Predicate {
            $0.receivedAt >= start && $0.receivedAt < end
        }))
        let figures = PeriodFigures(rows.map { NoticeSnapshot($0).ledgerItem }, period: .month,
                                    start: start, calendar: calendar)
        let categories = try EntryStore.categories(.outgoing, in: context)
        let key = Credit.dayKey(start, calendar: calendar)
        var result: [BudgetSnapshot] = []
        for budget in budgets {
            let category = categories.first { $0.id == budget.categoryID }
            let state: BudgetState?
            if let id = budget.categoryID {
                state = figures.budget(limit: budget.limit, categoryID: id)
            } else {
                state = figures.budget(limit: budget.limit)
            }
            guard let state else { continue }
            if warningsOnly {
                guard state.level != .ok else { continue }
                if budget.warnedMonth == key {
                    if budget.overLimits.contains(state.limit) { continue }
                    if state.level == .near && budget.nearLimits.contains(state.limit) { continue }
                }
            }
            result.append(BudgetSnapshot(id: budget.persistentModelID, category: category, state: state,
                                         monthKey: key))
        }
        return result.sorted {
            if ($0.category == nil) != ($1.category == nil) { return $0.category == nil }
            return $0.name < $1.name
        }
    }

    // Only acknowledge alerts accepted by the notification center. A changed limit can be changed back.
    static func markSent(_ warning: BudgetSnapshot, in context: ModelContext) throws {
        let id = warning.id
        let query = FetchDescriptor<StoredBudget>(predicate: #Predicate { $0.persistentModelID == id })
        guard let budget = try context.fetch(query).first else { return }
        let key = warning.monthKey
        if key < budget.warnedMonth {
            let calendar = LedgerFormat.calendar
            guard key == Credit.dayKey(Ledger.month(of: Date(), calendar: calendar), calendar: calendar) else { return }
        }
        try AfterSave.begin(in: context)
        if budget.warnedMonth != key {
            budget.warnedMonth = key
            budget.nearLimits = []
            budget.overLimits = []
        }
        if warning.state.level == .over {
            budget.overLimits.append(warning.state.limit)
        } else {
            budget.nearLimits.append(warning.state.limit)
        }
        try AfterSave.saveOnly(context)
    }

    static func set(limit: Int64, categoryID: String?, in context: ModelContext) throws {
        guard (1...Portfolio.maximumAmount).contains(limit) else { throw EntryError.amount }
        _ = try EntryStore.resolveCategory(categoryID, direction: .outgoing, in: context)
        let budgets = try context.fetch(FetchDescriptor<StoredBudget>())
        let budget = budgets.first { $0.categoryID == categoryID } ?? StoredBudget(categoryID: categoryID)
        try AfterSave.begin(in: context)
        if budget.modelContext == nil { context.insert(budget) }
        budget.limit = limit
        try AfterSave.commit(in: context)
        Task { await Reminders.shared.requestPermissionIfNeeded() }
    }

    static func remove(categoryID: String?, in context: ModelContext) throws {
        try AfterSave.begin(in: context)
        for budget in try context.fetch(FetchDescriptor<StoredBudget>()) where budget.categoryID == categoryID {
            context.delete(budget)
        }
        try AfterSave.commit(in: context)
    }
}
