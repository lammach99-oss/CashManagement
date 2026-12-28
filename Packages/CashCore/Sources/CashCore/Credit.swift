import Foundation

public enum CreditKind: String, Codable, CaseIterable {
    case card, loan, lent
}

public struct CreditTotals: Equatable {
    public let debts: Int64
    public let lent: Int64
    public let assets: Int64
    public let overpaid: Int64
    public var net: Int64 { Int64(clamping: Int128(assets) + Int128(lent) - Int128(debts) + Int128(overpaid)) }

    public init(debts: Int64, lent: Int64, assets: Int64, overpaid: Int64 = 0) {
        self.debts = debts
        self.lent = lent
        self.assets = assets
        self.overpaid = overpaid
    }

    public init(assets: Int64, balances: [(CreditKind, Int64)]) {
        var debts: Int128 = 0, lent: Int128 = 0, overpaid: Int128 = 0
        for (kind, owed) in balances {
            if owed < 0 {
                overpaid += kind == .lent ? Int128(owed) : -Int128(owed)
            } else if kind == .lent {
                lent += Int128(owed)
            } else {
                debts += Int128(owed)
            }
        }
        self.init(debts: Int64(clamping: debts), lent: Int64(clamping: lent), assets: assets,
                  overpaid: Int64(clamping: overpaid))
    }
}

public enum CreditSchedule: Equatable {
    case none
    case once(Date)
    case monthly(dueDay: Int, statementDay: Int?)
}

public struct CreditTerms: Equatable {
    public let kind: CreditKind
    public let schedule: CreditSchedule
    public let installment: Int64?
    public let firstDue: Date?

    public init(kind: CreditKind, schedule: CreditSchedule, installment: Int64? = nil, firstDue: Date? = nil) {
        self.kind = kind
        self.schedule = schedule
        self.installment = installment
        self.firstDue = firstDue
    }
}

extension Transfer {
    public var direction: Direction {
        switch self {
        case .payDebt, .lend, .betweenCards: return .outgoing
        case .borrow, .collect: return .incoming
        }
    }

    public func isSpending(for kind: CreditKind, paymentsAreSpending: Bool) -> Bool {
        self == .payDebt && kind == .loan && paymentsAreSpending
    }

    public static func move(for kind: CreditKind, direction: Direction) -> Transfer? {
        switch kind {
        case .card: return direction == .outgoing ? .payDebt : nil
        case .loan: return direction == .outgoing ? .payDebt : .borrow
        case .lent: return direction == .outgoing ? .lend : .collect
        }
    }
}

extension LedgerItem {
    public func creditEntry(for kind: CreditKind, since: Date, isOpening: Bool = false) -> CreditEntry? {
        guard !needsReview, !possibleDuplicate, let amount, amount > 0, let direction else { return nil }
        let increases: Bool
        switch transfer {
        case .betweenCards: return nil
        case .payDebt, .collect: increases = false
        case .borrow, .lend: increases = true
        // A loan payment booked as spending has no transfer label.
        case nil: increases = kind == .card && direction == .outgoing
        }
        return CreditEntry(amount: increases ? amount : -amount, date: date, since: since, isOpening: isOpening)
    }
}

public struct CreditEntry {
    public let amount: Int64
    public let date: Date
    public let since: Date
    public let isOpening: Bool

    public init(amount: Int64, date: Date, since: Date, isOpening: Bool = false) {
        self.amount = amount
        self.date = date
        self.since = since
        self.isOpening = isOpening
    }
}

public enum CreditState: Equatable {
    case toPay(amount: Int64, daysLeft: Int)
    case nothingDue(daysLeft: Int)
    case settled, notYet, open
}

public struct CreditStatus: Equatable {
    public let owed: Int64
    public let state: CreditState
    public let due: Date?
    public let nextDue: Date?
    public let statementKey: Int?

    public func conflictsWithCorrection(from opening: Int64?, to amount: Int64, billChanged: Bool) -> Bool {
        (amount != opening || billChanged) && owed != opening
    }
}

public struct CreditReminder: Equatable {
    public let fireDate: Date
    public let due: Date
    public let daysLeft: Int
}

public enum Credit {
    public static func parseAmount(_ raw: String, allowZero: Bool = true) -> Int64? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits: String
        if let separator = text.first(where: { !$0.isASCII || !$0.isNumber }) {
            guard "., \u{00A0}".contains(separator) else { return nil }
            let groups = text.split(separator: separator, omittingEmptySubsequences: false)
            guard (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else {
                return nil
            }
            digits = groups.joined()
        } else {
            digits = text
        }
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int64(digits),
              value <= Portfolio.maximumAmount, allowZero || value > 0 else { return nil }
        return value
    }

    /// Local calendar days stored as YYYYMMDD, independent of the device time zone.
    public static func dayKey(_ date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    public static func date(forDay key: Int, calendar: Calendar) -> Date? {
        calendar.date(from: DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100))
    }

    public static func isCurrentDue(_ date: Date, schedule: CreditSchedule, now: Date, calendar: Calendar) -> Bool {
        let current = cycle(schedule, today: calendar.startOfDay(for: now), offset: 0, calendar: calendar)
        return current.due.map { calendar.isDate(date, inSameDayAs: $0) } ?? false
    }

    public static func isPreviousBill(_ bill: Int64?, capturedAt date: Date, schedule: CreditSchedule,
                                      now: Date, calendar: Calendar) -> Bool {
        guard bill != nil else { return false }
        let current = cycle(schedule, today: calendar.startOfDay(for: now), offset: 0, calendar: calendar)
        return current.start.map { date < $0 } ?? false
    }

    public static func retainedBill(_ billed: Int64?, from prior: CreditSchedule, to schedule: CreditSchedule) -> Int64? {
        prior == schedule ? billed : nil
    }

    public static func status(typed: Int64, typedAt: Date, billed: Int64? = nil, createdAt: Date, terms: CreditTerms,
                              entries: [CreditEntry], settledStatement: Int?, now: Date,
                              calendar: Calendar) -> CreditStatus {
        let today = calendar.startOfDay(for: now)
        let current = cycle(terms.schedule, today: today, offset: 0, calendar: calendar)
        let first = terms.firstDue.map { calendar.startOfDay(for: $0) }
        let beforeFirst = first.map { today < $0 } ?? false
        let nextDue = beforeFirst ? first : cycle(terms.schedule, today: today, offset: 1, calendar: calendar).due
        let key = beforeFirst ? nil : current.start.map { dayKey($0, calendar: calendar) }

        var balance = Int128(typed)
        let hasCurrentBill = terms.kind == .card && billed != nil && typedAt <= now
            && current.start.map { typedAt >= $0 } == true
        var statement = hasCurrentBill ? Int128(billed ?? typed) : balance
        var payments = Int128(0)
        for entry in entries where entry.since > typedAt && entry.since <= now {
            balance += Int128(entry.amount)
            guard let start = current.start else { continue }
            // Retyping after close replaces the statement. Otherwise use the transaction date.
            if entry.isOpening || (typedAt < start && entry.date < start) {
                statement += Int128(entry.amount)
            } else if entry.amount < 0 {
                payments += Int128(entry.amount)
            }
        }

        let owed = Int64(clamping: balance)
        func result(_ state: CreditState) -> CreditStatus {
            CreditStatus(owed: owed, state: state, due: beforeFirst ? nil : current.due, nextDue: nextDue, statementKey: key)
        }
        if terms.kind != .card && owed <= 0 { return result(.settled) }
        if beforeFirst { return result(.notYet) }
        guard let due = current.due else { return result(.open) }
        let days = calendar.dateComponents([.day], from: today, to: due).day ?? 0
        if current.start == nil {
            return result(owed > 0 ? .toPay(amount: owed, daysLeft: days) : .settled)
        }
        // An explicit bill may already be overdue when the card is added.
        if due < calendar.startOfDay(for: createdAt), !hasCurrentBill { return result(.notYet) }
        if let key, settledStatement == key { return result(.settled) }
        if terms.kind != .card, let installment = terms.installment {
            statement = min(statement, Int128(installment))
        }
        guard statement > 0 else { return result(.nothingDue(daysLeft: days)) }
        let remaining = min(owed, Int64(clamping: statement + payments))
        return result(remaining > 0 ? .toPay(amount: remaining, daysLeft: days) : .settled)
    }

    public static func reminders(status: CreditStatus, terms: CreditTerms, daysBefore: Set<Int>,
                                 hour: Int, minute: Int, cycles: Int, now: Date,
                                 calendar: Calendar) -> [CreditReminder] {
        guard cycles > 0, terms.kind == .card || status.owed > 0 else { return [] }
        let waiting = status.state == .notYet && status.due == nil
        guard let current = waiting ? status.nextDue : status.due else { return [] }
        let today = calendar.startOfDay(for: now)
        var reminders: [CreditReminder] = []
        var seen = Set<Date>()
        let first = terms.firstDue.map { calendar.startOfDay(for: $0) } ?? .distantPast
        let advance = daysBefore.filter { $0 >= 0 }
        for index in 0..<cycles {
            let due: Date
            if index == 0 {
                if status.state == .settled || (status.state == .notYet && !waiting) { continue }
                due = current
            } else {
                guard let next = cycle(terms.schedule, today: waiting ? current : today, offset: index, calendar: calendar).due else { break }
                // Clamped statement days can give two consecutive cycles the same due date.
                if next == current && status.state != .settled { continue }
                due = next
            }
            var offsets = advance
            if index == 0, case .toPay = status.state { offsets.insert(-1) }
            let days = calendar.dateComponents([.day], from: today, to: due).day ?? 0
            for offset in offsets where offset <= days {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: due), due >= first,
                      let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                      fire > now, seen.insert(fire).inserted else { continue }
                reminders.append(CreditReminder(fireDate: fire, due: due, daysLeft: offset))
            }
        }
        return reminders.sorted { $0.fireDate < $1.fireDate }
    }

    private static func cycle(_ schedule: CreditSchedule, today: Date, offset: Int,
                              calendar: Calendar) -> (start: Date?, due: Date?) {
        switch schedule {
        case .none:
            return (nil, nil)
        case .once(let date):
            return (nil, offset == 0 ? calendar.startOfDay(for: date) : nil)
        case .monthly(let dueDay, let statementDay):
            if let statementDay {
                let closed = calendar.monthlyDate(day: statementDay, in: today) < today
                let close = calendar.monthlyDate(day: statementDay, in: today, monthOffset: closed ? offset : offset - 1)
                let candidate = calendar.monthlyDate(day: dueDay, in: close)
                let due = candidate > close ? candidate : calendar.monthlyDate(day: dueDay, in: close, monthOffset: 1)
                return (calendar.dateInterval(of: .day, for: close)?.end, due)
            }
            // Use the latest due date whose 20-day window has opened.
            let horizon = calendar.date(byAdding: .day, value: 20, to: today) ?? today
            let opened = calendar.monthlyDate(day: dueDay, in: horizon) <= horizon
            let due = calendar.monthlyDate(day: dueDay, in: horizon, monthOffset: opened ? offset : offset - 1)
            let start = calendar.date(byAdding: .day, value: -20, to: due) ?? today
            return (calendar.startOfDay(for: start), due)
        }
    }
}
