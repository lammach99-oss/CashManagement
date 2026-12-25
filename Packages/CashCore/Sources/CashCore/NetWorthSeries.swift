import Foundation

public struct NetWorthSeries {
    public typealias Day = (day: Date, totals: CreditTotals)

    public enum Range: Int, CaseIterable {
        case month = 1, threeMonths = 3, year = 12, all = 0
    }

    public struct Point: Equatable {
        public let day: Date
        public let net: Int64
    }

    public struct Change {
        public let amount: Int64
        public let percent: Double?
    }

    public let points: [Point]
    public let change: Change?

    public init(_ rows: [Day], range: Range, today: Date, calendar: Calendar) {
        let end = calendar.startOfDay(for: today)
        let start = range == .all ? Date.distantPast
            : calendar.date(byAdding: .month, value: -range.rawValue, to: end) ?? .distantPast
        var values: [Date: Int64] = [:]
        var prior: Point?
        for row in rows {
            let day = calendar.startOfDay(for: row.day)
            if day < start {
                if day >= (prior?.day ?? .distantPast) { prior = Point(day: day, net: row.totals.net) }
            } else if day <= end {
                values[day] = row.totals.net
            }
        }
        guard !values.isEmpty else {
            points = []
            change = nil
            return
        }
        if values[start] == nil { values[start] = prior?.net }
        let known = values.map { Point(day: $0.key, net: $0.value) }.sorted { $0.day < $1.day }
        let first = known[0], last = known[known.count - 1]
        let delta = Int128(last.net) - Int128(first.net)
        change = Change(amount: Int64(clamping: delta), percent: first.net > 0 ? Double(delta) * 100 / Double(first.net) : nil)
        points = Self.sample(known, from: first.day, to: last.day, calendar: calendar)
    }

    // Select calendar days before filling gaps so long sparse histories cost at most 120 lookups.
    private static func sample(_ known: [Point], from first: Date, to last: Date, calendar: Calendar) -> [Point] {
        let span = calendar.dateComponents([.day], from: first, to: last).day ?? 0
        guard span > 0 else { return known }
        let steps = span < 120 ? span : 117
        var days: Set<Date> = [first, last]
        for step in 1..<steps {
            if let day = calendar.date(byAdding: .day, value: step * span / steps, to: first) {
                days.insert(day)
            }
        }
        if let low = known.min(by: { $0.net < $1.net }) { days.insert(low.day) }
        if let high = known.max(by: { $0.net < $1.net }) { days.insert(high.day) }

        var index = 0
        return days.sorted().map { day in
            while index + 1 < known.count && known[index + 1].day <= day { index += 1 }
            return Point(day: day, net: known[index].net)
        }
    }
}
