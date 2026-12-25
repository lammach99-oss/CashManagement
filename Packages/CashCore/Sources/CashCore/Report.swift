import Foundation

public enum ReportPeriod: String, CaseIterable, Hashable {
    case month, quarter, year
}

public enum Report {
    public static func start(of period: ReportPeriod, containing date: Date, calendar: Calendar) -> Date {
        let month = Ledger.month(of: date, calendar: calendar)
        switch period {
        case .month: return month
        case .quarter:
            let offset = (calendar.component(.month, from: month) - 1) % 3
            return calendar.date(byAdding: .month, value: -offset, to: month) ?? month
        case .year: return calendar.dateInterval(of: .year, for: date)?.start ?? month
        }
    }

    public static func shift(_ start: Date, by count: Int, period: ReportPeriod, calendar: Calendar) -> Date {
        let months = period == .quarter ? 3 : 1
        return calendar.date(byAdding: period == .year ? .year : .month,
                             value: count * months, to: start) ?? start
    }
}
