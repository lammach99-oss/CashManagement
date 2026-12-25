import CashCore
import Foundation
import SwiftData

struct CreditDraft {
    var kind: CreditKind
    var name = ""
    var amount: Int64?
    var schedule: CreditSchedule = .none
    var limit: Int64?
    var installment: Int64?
    var plan: InstallmentPlan?
    var paidPeriods = 0
    var paymentsAreSpending = false
    var spendingCategoryID: String?
    var note = ""
    var remindersOn = true
    var daysBefore: Set<Int> = [3, 1, 0]
    var hour = 9
    var minute = 0
    var openingCard: CardChoice = .none
    var firstDue: Date?
    var originalAmount: Int64?
    var originalPaidPeriods: Int?

    var openingEntry: EntryDraft? {
        guard openingCard != .none else { return nil }
        // A new credit cannot own any of the notices already on file.
        return EntryDraft(direction: kind == .lent ? .outgoing : .incoming, amount: amount,
                          card: openingCard, moveCreditID: UUID().uuidString)
    }
}

struct CreditSnapshot: Identifiable, Hashable {
    let id: PersistentIdentifier
    let kind: CreditKind
    let name: String
    let status: CreditStatus
    let schedule: CreditSchedule
    let limit: Int64?
    let installment: Int64?
    let plan: InstallmentPlan?
    let paidPeriods: Int
    let paymentsAreSpending: Bool
    let spendingCategoryID: String?
    let note: String
    let remindersOn: Bool
    let colorIndex: Int

    var isDone: Bool { kind != .card && status.owed <= 0 }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct CreditMoveDraft {
    var creditID: PersistentIdentifier
    var transfer: Transfer
    var amount: Int64?
    var card: CardChoice = .none
    var date = Date()
    var note = ""
}

enum CreditError: LocalizedError {
    case missing, name, amount, schedule, reminders, plan, move

    var errorDescription: String? {
        switch self {
        case .missing: return "Không tìm thấy khoản vay hoặc thẻ này."
        case .name: return "Hãy nhập tên, không nhập số thẻ."
        case .amount: return "Hãy kiểm tra số tiền, hạn mức và số tiền trả mỗi kỳ."
        case .schedule: return "Hãy kiểm tra hạn trả và ngày chốt sao kê."
        case .reminders: return "Hãy chọn ngày và giờ nhắc hợp lệ."
        case .plan: return "Hãy kiểm tra thông tin trả góp và số kỳ đã trả."
        case .move: return "Giao dịch không phù hợp với khoản này. Hãy kiểm tra loại giao dịch và ví."
        }
    }
}

@MainActor
enum CreditStore {
    static let didChange = Notification.Name("CashManagement.CreditsChanged")

    static func find(_ id: PersistentIdentifier, in context: ModelContext) throws -> StoredCredit {
        let query = FetchDescriptor<StoredCredit>(predicate: #Predicate { $0.persistentModelID == id })
        guard let credit = try context.fetch(query).first else { throw CreditError.missing }
        return credit
    }

    private static func snapshot(_ credit: StoredCredit, now: Date) throws -> CreditSnapshot {
        let status = credit.status(now: now)
        let plan = try credit.planData.map { try JSONDecoder().decode(InstallmentPlan.self, from: $0) }
        let paid = try plan.map { try $0.result().get().paidPeriods(owed: status.owed) } ?? 0
        return CreditSnapshot(id: credit.persistentModelID, kind: credit.kind, name: credit.name,
                              status: status, schedule: credit.schedule, limit: credit.limit,
                              installment: credit.installment, plan: plan, paidPeriods: paid,
                              paymentsAreSpending: credit.paymentsAreSpending,
                              spendingCategoryID: credit.spendingCategoryID, note: credit.note,
                              remindersOn: credit.remindersOn, colorIndex: credit.colorIndex)
    }

    static func load(in context: ModelContext) throws -> [CreditSnapshot] {
        let now = Date()
        return try context.fetch(FetchDescriptor<StoredCredit>()).map { try snapshot($0, now: now) }.sorted {
            if $0.isDone != $1.isDone { return !$0.isDone }
            let a = $0.status.state == .notYet ? $0.status.nextDue : $0.status.due
            let b = $1.status.state == .notYet ? $1.status.nextDue : $1.status.due
            if a != b { return (a ?? .distantFuture) < (b ?? .distantFuture) }
            return $0.name < $1.name
        }
    }

    static func totals(in context: ModelContext) throws -> CreditTotals {
        let now = Date()
        let credits = try context.fetch(FetchDescriptor<StoredCredit>())
        let assets = try AssetStore.load(in: context).map(\.amount)
        return CreditTotals(assets: Portfolio.total(assets), balances: credits.map { ($0.kind, $0.status(now: now).owed) })
    }

    static func draft(for id: PersistentIdentifier, in context: ModelContext) throws -> CreditDraft {
        let credit = try find(id, in: context)
        let value = try snapshot(credit, now: Date())
        return CreditDraft(kind: value.kind, name: value.name, amount: value.status.owed, schedule: value.schedule,
                           limit: value.limit, installment: value.installment, plan: value.plan,
                           paidPeriods: value.paidPeriods, paymentsAreSpending: value.paymentsAreSpending,
                           spendingCategoryID: credit.spendingCategoryID, note: value.note,
                           remindersOn: value.remindersOn, daysBefore: Set(credit.reminderDays),
                           hour: credit.hour, minute: credit.minute, firstDue: credit.terms.firstDue,
                           originalAmount: value.status.owed, originalPaidPeriods: value.paidPeriods)
    }

    @discardableResult
    static func save(_ draft: CreditDraft, editing id: PersistentIdentifier?, accepting: [EntryWarning] = [],
                     in context: ModelContext) throws -> PersistentIdentifier {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.filter(\.isNumber).count < 12 else { throw CreditError.name }
        guard (0...23).contains(draft.hour), (0...59).contains(draft.minute),
              draft.daysBefore.isSubset(of: [0, 1, 3, 5, 7]) else { throw CreditError.reminders }
        let now = Date()
        let old = try id.map { try find($0, in: context) }
        let previous = try old.map { try snapshot($0, now: now) }
        if let previous, previous.kind != draft.kind { throw CreditError.move }
        let opening = draft.openingCard != .none
        if opening {
            guard case .asset = draft.openingCard, old == nil, draft.kind != .card else { throw CreditError.move }
        }

        var dueDate: Date?, dueDay: Int?, statement: Int?
        switch draft.schedule {
        case .none: break
        case .once(let date):
            dueDate = date
            if draft.plan != nil { dueDay = LedgerFormat.calendar.component(.day, from: date) }
        case .monthly(let day, let close):
            guard (1...31).contains(day), (1...31).contains(close ?? 1) else { throw CreditError.schedule }
            dueDay = day
            if draft.plan != nil, let firstDue = draft.firstDue {
                dueDate = firstDue
                dueDay = LedgerFormat.calendar.component(.day, from: firstDue)
            }
            statement = draft.kind == .card ? close : nil
        }
        let dueKey = dueDate.map { Credit.dayKey($0, calendar: LedgerFormat.calendar) }
        var amount = draft.amount
        var installment = draft.kind == .card ? nil : draft.installment
        let limit = draft.kind == .card ? draft.limit : nil
        let retype: Bool
        if let plan = draft.plan {
            guard draft.kind == .loan, case .success(let result) = plan.result(),
                  (0...plan.months).contains(draft.paidPeriods) else { throw CreditError.plan }
            let prior = try previous?.plan?.result().get()
            let progress = draft.paidPeriods == draft.originalPaidPeriods
                ? (previous?.paidPeriods ?? draft.paidPeriods) : draft.paidPeriods
            amount = result.open(afterPaid: progress, previous: prior, owed: previous?.status.owed)
            installment = result.monthlyPayment
            retype = previous?.status.owed != amount
        } else {
            retype = previous == nil || (draft.originalAmount != amount && previous?.status.owed != amount)
        }
        let range = 1...Portfolio.maximumAmount
        guard let amount, (!retype || (0...Portfolio.maximumAmount).contains(amount) ||
                           (draft.plan != nil && previous != nil && amount < 0)),
              range.contains(limit ?? 1), range.contains(installment ?? 1) else { throw CreditError.amount }
        let planData = try draft.plan.map { try JSONEncoder().encode($0) }
        let spending = draft.kind == .loan && draft.paymentsAreSpending
        let category = try EntryStore.resolveCategory(spending ? draft.spendingCategoryID : nil,
                                                      direction: .outgoing, in: context)
        let credit: StoredCredit
        if let old {
            credit = old
        } else {
            let count = try context.fetchCount(FetchDescriptor<StoredCredit>())
            credit = StoredCredit(kind: draft.kind, name: name, colorIndex: count % 8, now: now)
            context.insert(credit)
        }
        let reclassify = credit.paymentsAreSpending != spending || credit.spendingCategoryID != category?.id
        if retype || credit.dueDateKey != dueKey || credit.dueDay != dueDay || credit.statementDay != statement {
            credit.settledStatement = nil
        }
        if retype, draft.plan != nil, let previous, previous.plan != nil {
            // Change principal by the repricing difference. Payments stay live, including later edits/deletions.
            credit.typed = Int64(clamping: Int128(credit.typed) + Int128(amount) - Int128(previous.status.owed))
        } else if retype {
            credit.typed = opening ? 0 : amount
            // Even on a clock with coarse resolution the opening must follow the zero balance.
            credit.typedAt = opening ? now.addingTimeInterval(-0.001) : now
        }
        credit.name = name
        credit.updatedAt = now
        credit.dueDateKey = dueKey
        credit.dueDay = dueDay
        credit.statementDay = statement
        credit.limit = limit
        credit.installment = installment
        credit.planData = planData
        credit.paymentsAreSpending = spending
        credit.spendingCategoryID = category?.id
        credit.note = draft.note
        credit.remindersOn = draft.remindersOn
        credit.reminderDays = draft.daysBefore.sorted()
        credit.hour = draft.hour
        credit.minute = draft.minute
        if reclassify && credit.kind == .loan {
            for entry in credit.entries ?? [] where entry.direction == Direction.outgoing.rawValue {
                classify(entry, as: .payDebt, on: credit, category: category)
            }
        }
        if var entry = draft.openingEntry {
            entry.amount = amount
            do {
                let row = try EntryStore.stage(entry, editing: nil, accepting: accepting, move: credit, in: context)
                row.isCreditOpening = true
            } catch {
                context.rollback()
                throw error
            }
        }
        try EntryStore.commit(in: context)
        if draft.remindersOn && draft.schedule != .none {
            Task { await Reminders.shared.requestPermissionIfNeeded() }
        }
        return credit.persistentModelID
    }

    static func delete(id: PersistentIdentifier, in context: ModelContext) throws {
        let credit = try find(id, in: context)
        let entries = credit.entries ?? []
        let groups = try Set(entries.compactMap(\.amount)).map { amount in
            (amount, try EntryStore.peers(amount, in: context))
        }
        try RecurringStore.deletingCard(.credit(id), in: context)
        for entry in entries {
            entry.credit = nil
            entry.creditAt = nil
        }
        for (amount, rows) in groups {
            for direction in Set(rows.compactMap(\.direction)) {
                EntryStore.recount(amount, direction: direction, in: rows)
            }
        }
        context.delete(credit)
        try EntryStore.commit(in: context)
    }

    static func markSettled(id: PersistentIdentifier, in context: ModelContext) throws {
        let credit = try find(id, in: context)
        let now = Date()
        guard case .monthly = credit.schedule, let key = credit.status(now: now).statementKey else { throw CreditError.schedule }
        credit.settledStatement = key
        credit.updatedAt = now
        try EntryStore.commit(in: context)
    }

    static func newMove(for id: PersistentIdentifier, in context: ModelContext) throws -> CreditMoveDraft {
        let credit = try find(id, in: context)
        let status = credit.status(now: Date())
        var amount: Int64?
        if case .toPay(let due, _) = status.state {
            amount = due
        } else if status.owed > 0 {
            amount = min(credit.installment ?? status.owed, status.owed)
        }
        return CreditMoveDraft(creditID: id, transfer: credit.kind == .lent ? .collect : .payDebt,
                               amount: amount, card: try EntryStore.newDraft(in: context).card)
    }

    private static func entry(for move: CreditMoveDraft, on credit: StoredCredit) throws -> EntryDraft {
        if case .credit = move.card { throw CreditError.move }
        let direction = move.transfer.direction
        guard Transfer.move(for: credit.kind, direction: direction) == move.transfer else { throw CreditError.move }
        let spending = move.transfer.isSpending(for: credit.kind, paymentsAreSpending: credit.paymentsAreSpending)
        let category = spending ? credit.spendingCategoryID : nil
        return EntryDraft(direction: direction, amount: move.amount, categoryID: category,
                          content: move.note, date: move.date, card: move.card, moveCreditID: credit.reminderID)
    }

    static func preview(for move: CreditMoveDraft, in context: ModelContext) throws -> WalletPreview? {
        let credit = try find(move.creditID, in: context)
        return try EntryStore.preview(entry(for: move, on: credit), editing: nil, in: context)
    }

    static func warnings(for move: CreditMoveDraft, in context: ModelContext) throws -> [EntryWarning] {
        let credit = try find(move.creditID, in: context)
        return try EntryStore.warnings(for: entry(for: move, on: credit), editing: nil, in: context)
    }

    @discardableResult
    static func record(_ move: CreditMoveDraft, accepting: [EntryWarning],
                       in context: ModelContext) throws -> PersistentIdentifier {
        let credit = try find(move.creditID, in: context)
        let row = try EntryStore.stage(entry(for: move, on: credit), editing: nil, accepting: accepting,
                                       move: credit, in: context)
        try EntryStore.commit(in: context)
        return row.persistentModelID
    }

    static func entries(of id: PersistentIdentifier, in context: ModelContext) throws -> [NoticeSnapshot] {
        let credit = try find(id, in: context)
        return (credit.entries ?? []).map(NoticeSnapshot.init).sorted { $0.receivedAt > $1.receivedAt }
    }

    static func choices(forNotice id: PersistentIdentifier, in context: ModelContext) throws -> [CreditSnapshot] {
        let row = try EntryStore.record(id, in: context)
        guard !row.isManual, row.processed, row.reviewReason == nil,
              let direction = row.direction.flatMap(Direction.init(rawValue:)) else { return [] }
        return try load(in: context).filter { Transfer.move(for: $0.kind, direction: direction) != nil }
    }

    static func classify(_ row: StoredNotice, as transfer: Transfer, on credit: StoredCredit,
                         category: SpendingCategory?) {
        let spending = transfer.isSpending(for: credit.kind, paymentsAreSpending: credit.paymentsAreSpending)
        row.transferKind = spending ? nil : transfer.rawValue
        row.categoryID = spending ? category?.id : nil
        row.categoryName = spending ? category?.name : nil
    }

    static func link(notice id: PersistentIdentifier, to creditID: PersistentIdentifier?,
                     in context: ModelContext) throws {
        let row = try EntryStore.record(id, in: context)
        guard !row.isManual, row.processed, row.reviewReason == nil,
              let amount = row.amount, let direction = row.direction.flatMap(Direction.init(rawValue:))
        else { throw CreditError.move }
        let rows = try EntryStore.peers(amount, in: context)
        let credit = try creditID.map { try find($0, in: context) }
        // Choosing the same credit again must keep an inherited payment date.
        if let credit, row.credit === credit { return }
        let now = Date()
        if let credit {
            guard let transfer = Transfer.move(for: credit.kind, direction: direction) else { throw CreditError.move }
            let category = try EntryStore.resolveCategory(credit.spendingCategoryID, direction: .outgoing, in: context)
            classify(row, as: transfer, on: credit, category: category)
        } else {
            row.transferKind = nil
        }
        row.credit?.updatedAt = now
        row.credit = credit
        // A directly linked bank payment uses its receipt date, even on a later relink.
        row.creditAt = nil
        row.isCreditOpening = false
        credit?.updatedAt = now
        EntryStore.recount(amount, direction: direction.rawValue, in: rows)
        try EntryStore.commit(in: context)
    }

    static func sheetCredits(in context: ModelContext) throws -> [SheetCredit] {
        let now = Date()
        return try context.fetch(FetchDescriptor<StoredCredit>(sortBy: [SortDescriptor(\.name)])).map { credit in
            let status = credit.status(now: now)
            let toPay: Int64?
            switch status.state {
            case .toPay(let value, _): toPay = value
            case .nothingDue, .settled: toPay = 0
            case .open, .notYet: toPay = nil
            }
            return SheetCredit(name: credit.name, kind: credit.kind, owed: status.owed, limit: credit.limit,
                               toPay: toPay, due: status.state == .notYet ? status.nextDue : status.due,
                               updated: credit.updatedAt)
        }
    }

    static func changed(in context: ModelContext, source: Notification.Name) {
        DailyTotal.record(in: context)
        NotificationCenter.default.post(name: source, object: nil)
        NotificationCenter.default.post(name: didChange, object: nil)
        if source == NoticeStore.didChange {
            Task { await Reminders.shared.refresh() }
        }
    }
}
