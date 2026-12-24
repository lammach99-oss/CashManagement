import Foundation

public enum CreditKind: String, Codable, CaseIterable {
    case card, loan, lent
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

    public init(kind: CreditKind, schedule: CreditSchedule, installment: Int64? = nil) {
        self.kind = kind
        self.schedule = schedule
        self.installment = installment
    }
}

extension Transfer {
    public var direction: Direction {
        switch self {
        case .payDebt, .lend: return .outgoing
        case .borrow, .collect: return .incoming
        }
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
    public func creditEntry(for kind: CreditKind, since: Date) -> CreditEntry? {
        guard !needsReview, !possibleDuplicate, let amount, amount > 0, let direction else { return nil }
        let increases: Bool
        switch transfer {
        case .payDebt, .collect: increases = false
        case .borrow, .lend: increases = true
        // A loan payment booked as spending has no transfer label.
        case nil: increases = kind == .card && direction == .outgoing
        }
        return CreditEntry(amount: increases ? amount : -amount, date: date, since: since)
    }
}

public struct CreditEntry {
    public let amount: Int64
    public let date: Date
    public let since: Date

    public init(amount: Int64, date: Date, since: Date) {
        self.amount = amount
        self.date = date
        self.since = since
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
}

public struct CreditReminder: Equatable {
    public let fireDate: Date
    public let due: Date
    public let daysLeft: Int
}

public enum Credit {
    public static func status(typed: Int64, typedAt: Date, createdAt: Date, terms: CreditTerms,
                              entries: [CreditEntry], settledDue: Date?, now: Date,
                              calendar: Calendar) -> CreditStatus {
        let today = calendar.startOfDay(for: now)
        let current = cycle(terms.schedule, today: today, offset: 0, calendar: calendar)
        let nextDue = cycle(terms.schedule, today: today, offset: 1, calendar: calendar).due

        var balance = Int128(typed)
        var statement = balance
        var payments = Int128(0)
        for entry in entries where entry.since > typedAt && entry.since <= now {
            balance += Int128(entry.amount)
            guard let start = current.start else { continue }
            // Retyping after close replaces the statement. Otherwise use the transaction date.
            if typedAt < start && entry.date < start {
                statement += Int128(entry.amount)
            } else if entry.amount < 0 {
                payments += Int128(entry.amount)
            }
        }

        let owed = Int64(clamping: balance)
        func result(_ state: CreditState) -> CreditStatus {
            CreditStatus(owed: owed, state: state, due: current.due, nextDue: nextDue)
        }
        if terms.kind != .card && owed <= 0 { return result(.settled) }
        guard let due = current.due else { return result(.open) }
        let days = calendar.dateComponents([.day], from: today, to: due).day ?? 0
        if current.start == nil {
            return result(owed > 0 ? .toPay(amount: owed, daysLeft: days) : .settled)
        }
        if due < calendar.startOfDay(for: createdAt) { return result(.notYet) }
        if let settledDue, calendar.isDate(settledDue, inSameDayAs: due) { return result(.settled) }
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
        guard cycles > 0, let current = status.due, terms.kind == .card || status.owed > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        var reminders: [CreditReminder] = []
        var seen = Set<Date>()
        let advance = daysBefore.filter { $0 >= 0 }
        for index in 0..<cycles {
            let due: Date
            if index == 0 {
                if status.state == .settled || status.state == .notYet { continue }
                due = current
            } else {
                guard let next = cycle(terms.schedule, today: today, offset: index, calendar: calendar).due else { break }
                // Clamped statement days can give two consecutive cycles the same due date.
                if next == current { continue }
                due = next
            }
            var offsets = advance
            if index == 0 { offsets.insert(-1) }
            let days = calendar.dateComponents([.day], from: today, to: due).day ?? 0
            for offset in offsets where offset <= days {
                guard let day = calendar.date(byAdding: .day, value: -offset, to: due),
                      let fire = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day),
                      fire > now, seen.insert(fire).inserted else { continue }
                reminders.append(CreditReminder(fireDate: fire, due: due, daysLeft: offset))
            }
        }
        return reminders.sorted { $0.fireDate < $1.fireDate }
    }

    private static func cycle(_ schedule: CreditSchedule, today: Date, offset: Int,
                              calendar: Calendar) -> (start: Date?, due: Date?) {
        // Anchor to the first of each month so February cannot shift later due dates.
        func day(_ number: Int, in date: Date, monthOffset: Int = 0) -> Date {
            let first = Ledger.month(of: date, calendar: calendar)
            let month = calendar.date(byAdding: .month, value: monthOffset, to: first) ?? first
            let last = calendar.range(of: .day, in: .month, for: month)?.count ?? 31
            let index = min(max(number, 1), min(31, last)) - 1
            return calendar.startOfDay(for: calendar.date(byAdding: .day, value: index, to: month) ?? month)
        }

        switch schedule {
        case .none:
            return (nil, nil)
        case .once(let date):
            return (nil, offset == 0 ? calendar.startOfDay(for: date) : nil)
        case .monthly(let dueDay, let statementDay):
            if let statementDay {
                let closed = day(statementDay, in: today) < today
                let close = day(statementDay, in: today, monthOffset: closed ? offset : offset - 1)
                let candidate = day(dueDay, in: close)
                let due = candidate > close ? candidate : day(dueDay, in: close, monthOffset: 1)
                return (calendar.dateInterval(of: .day, for: close)?.end, due)
            }
            // Use the latest due date whose 20-day window has opened.
            let horizon = calendar.date(byAdding: .day, value: 20, to: today) ?? today
            let opened = day(dueDay, in: horizon) <= horizon
            let due = day(dueDay, in: horizon, monthOffset: opened ? offset : offset - 1)
            let start = calendar.date(byAdding: .day, value: -20, to: due) ?? today
            return (calendar.startOfDay(for: start), due)
        }
    }
}
