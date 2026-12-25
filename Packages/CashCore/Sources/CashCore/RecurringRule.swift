import Foundation

public struct RecurringRule {
    public struct Schedule {
        public fileprivate(set) var open: [Date] = []
        public fileprivate(set) var nextDue: Date?
        public fileprivate(set) var reminders: [CreditReminder] = []
    }

    private let day: Int
    private let everyMonths: Int
    private let start: Date
    private let end: Date?
    private let handled: Set<Date>

    public init(day: Int, everyMonths: Int, start: Date, end: Date? = nil, handled: Set<Date> = []) {
        self.day = day
        self.everyMonths = everyMonths
        self.start = start
        self.end = end
        self.handled = handled
    }

    /// Today belongs to open dates. The next due date is strictly later.
    /// Each unhandled cycle with at least one future alert counts once.
    public func schedule(now: Date, hour: Int, cycles: Int, calendar: Calendar) -> Schedule {
        var result = Schedule()
        guard everyMonths > 0 else { return result }
        let today = calendar.startOfDay(for: now)
        let first = calendar.startOfDay(for: start)
        let last = end.map { calendar.startOfDay(for: $0) } ?? .distantFuture
        // By month, so moving the due day does not reopen a month that was already handled.
        let done = Set(handled.map { Ledger.month(of: $0, calendar: calendar) })
        var remaining = cycles
        var due = calendar.monthlyDate(day: day, in: first)
        while due <= last {
            if due >= first && !done.contains(Ledger.month(of: due, calendar: calendar)) {
                if due <= today {
                    result.open.append(due)
                } else if result.nextDue == nil {
                    result.nextDue = due
                }
                if remaining > 0, let tomorrow = calendar.date(byAdding: .day, value: 1, to: due), tomorrow >= today {
                    for date in [due, tomorrow] {
                        guard let fire = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date),
                              fire > now else { continue }
                        result.reminders.append(CreditReminder(fireDate: fire, due: due, daysLeft: date == due ? 0 : -1))
                    }
                    if result.reminders.last?.due == due { remaining -= 1 }
                }
                if result.nextDue != nil && remaining <= 0 { break }
            }
            let next = calendar.monthlyDate(day: day, in: due, monthOffset: everyMonths)
            guard next > due else { break }
            due = next
        }
        return result
    }
}
