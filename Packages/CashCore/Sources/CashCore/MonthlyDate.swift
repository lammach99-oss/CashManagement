import Foundation

public extension Calendar {
    // Anchor to the first of each month so February cannot shift later due dates.
    func monthlyDate(day: Int, in date: Date, monthOffset: Int = 0) -> Date {
        let first = Ledger.month(of: date, calendar: self)
        let month = self.date(byAdding: .month, value: monthOffset, to: first) ?? first
        let last = range(of: .day, in: .month, for: month)?.count ?? 31
        let index = min(max(day, 1), min(31, last)) - 1
        return startOfDay(for: self.date(byAdding: .day, value: index, to: month) ?? month)
    }
}
