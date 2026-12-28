import Foundation

public enum ShortAmount {
    public static let masked = "\u{2022}\u{2022}\u{2022}"

    public static func format(_ value: Int64, hidden: Bool = false) -> String {
        if hidden { return masked }
        let magnitude = value.magnitude
        if magnitude < 1_000 {
            return "\(magnitude)"
        }
        let step: UInt64
        let suffix: String
        if magnitude >= 1_000_000_000 {
            step = 100_000_000
            suffix = "tỷ"
        } else if magnitude >= 1_000_000 {
            step = 100_000
            suffix = "tr"
        } else {
            step = 100
            suffix = "k"
        }
        let tenths = magnitude / step
        let whole = tenths / 10
        let fraction = tenths % 10
        if fraction == 0 {
            return "\(whole)\(suffix)"
        }
        return "\(whole),\(fraction)\(suffix)"
    }
}

public struct CalendarDayCell: Equatable, Hashable, Identifiable {
    public let date: Date
    public let day: Int
    public let isInMonth: Bool
    public let isSunday: Bool
    public let isToday: Bool
    public let isFuture: Bool
    public let incoming: Int64
    public let outgoing: Int64
    public let itemCount: Int
    public let hasGap: Bool

    public var hasActivity: Bool { itemCount > 0 || hasGap }

    public var id: Date { date }
    public var isSelectable: Bool { isInMonth && !isFuture }
}

public struct MonthGrid: Equatable {
    public let monthStart: Date
    public let summary: PeriodTotals
    public let weeks: [[CalendarDayCell]]
    public let defaultSelectedDay: Date

    public var monthDays: [CalendarDayCell] {
        weeks.flatMap { $0 }.filter(\.isInMonth)
    }

    public func cell(for day: Date) -> CalendarDayCell? {
        weeks.flatMap { $0 }.first { $0.date == day && $0.isInMonth }
    }

    public static func make<ID>(
        _ items: [LedgerItem<ID>],
        month: Date,
        now: Date,
        calendar: Calendar,
        gapDates: [Date] = []
    ) -> MonthGrid {
        let monthStart = Ledger.month(of: month, calendar: calendar)
        let figures = PeriodFigures(items, period: .month, start: monthStart, calendar: calendar)
        let todayStart = calendar.startOfDay(for: now)
        let dayCount = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 28

        let firstWeekday = calendar.component(.weekday, from: monthStart)
        let leading = (firstWeekday + 5) % 7
        let trailing = (7 - ((leading + dayCount) % 7)) % 7
        let totalCells = leading + dayCount + trailing

        let gapDays = Set(gapDates.map { calendar.startOfDay(for: $0) })
        let days = Dictionary(uniqueKeysWithValues: figures.chartBuckets.map { ($0.start, $0) })

        var cells: [CalendarDayCell] = []
        cells.reserveCapacity(totalCells)

        for index in 0..<totalCells {
            let offset = index - leading
            let rawDate = calendar.date(byAdding: .day, value: offset, to: monthStart) ?? monthStart
            let dayDate = calendar.startOfDay(for: rawDate)
            let dayNumber = calendar.component(.day, from: dayDate)
            let isInMonth = offset >= 0 && offset < dayCount
            let isSunday = calendar.component(.weekday, from: dayDate) == 1
            let isToday = dayDate == todayStart
            let isFuture = dayDate > todayStart

            let bucket = days[dayDate]
            cells.append(CalendarDayCell(
                date: dayDate,
                day: dayNumber,
                isInMonth: isInMonth,
                isSunday: isSunday,
                isToday: isToday,
                isFuture: isFuture,
                incoming: bucket?.incoming ?? 0,
                outgoing: bucket?.outgoing ?? 0,
                itemCount: bucket?.itemCount ?? 0,
                hasGap: isInMonth && gapDays.contains(dayDate)
            ))
        }

        let weeks = stride(from: 0, to: cells.count, by: 7).map { start in
            Array(cells[start..<min(start + 7, cells.count)])
        }

        let inMonthCells = cells.filter(\.isInMonth)
        let currentMonth = Ledger.month(of: now, calendar: calendar)
        let defaultSelectedDay: Date
        if currentMonth == monthStart {
            defaultSelectedDay = todayStart
        } else if let lastWithItems = inMonthCells.last(where: { $0.isSelectable && $0.hasActivity }) {
            defaultSelectedDay = lastWithItems.date
        } else if let lastSelectable = inMonthCells.last(where: \.isSelectable) {
            defaultSelectedDay = lastSelectable.date
        } else {
            defaultSelectedDay = monthStart
        }

        return MonthGrid(
            monthStart: monthStart,
            summary: figures.totals,
            weeks: weeks,
            defaultSelectedDay: defaultSelectedDay
        )
    }
}
