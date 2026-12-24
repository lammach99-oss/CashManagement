import Foundation

public enum ReportPeriod: String, CaseIterable, Hashable {
    case month, quarter, year
}

public struct ReportBucket: Equatable {
    public let start: Date
    public let end: Date
    public let incoming: Int64
    public let outgoing: Int64
}

public struct CashFlowReport: Equatable {
    public let start: Date
    public let end: Date
    public let incoming: Int64
    public let outgoing: Int64
    public var net: Int64 { Int64(clamping: Int128(incoming) - Int128(outgoing)) }
    public let previousOutgoing: Int64?
    public let buckets: [ReportBucket]
    public let reviewCount: Int
    public let duplicateCount: Int
}

public struct CategoryTotal<ItemID>: Hashable, Identifiable {
    public let categoryID: String?
    public let amount: Int64
    public let percent: Int
    public var id: String? { categoryID }
}

public enum Report {
    public static func outgoingByCategory<ID>(_ items: [LedgerItem<ID>], from start: Date,
                                              to end: Date) -> [CategoryTotal<ID>] {
        var amounts: [String?: Int64] = [:]
        var remaining = Int64.max
        for item in items where item.date >= start && item.date < end && item.direction == .outgoing {
            guard item.countsInTotals, let amount = item.amount, amount > 0 else { continue }
            // Attribute only the part included before the report's Int64 saturation point.
            let counted = min(remaining, amount)
            amounts[item.categoryID, default: 0] += counted
            remaining -= counted
        }
        let rows = amounts.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return ($0.key ?? "") < ($1.key ?? "")
        }
        let shares = Portfolio.percents(rows.map(\.value))
        return zip(rows, shares).map { row, share in
            CategoryTotal<ID>(categoryID: row.key, amount: row.value, percent: share)
        }
    }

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

    private struct Totals {
        var incoming: Int64 = 0
        var outgoing: Int64 = 0

        mutating func add(_ amount: Int64, _ direction: Direction) {
            switch direction {
            case .incoming: incoming = Int64(clamping: Int128(incoming) + Int128(amount))
            case .outgoing: outgoing = Int64(clamping: Int128(outgoing) + Int128(amount))
            }
        }
    }

    public static func make<ID>(_ items: [LedgerItem<ID>], period: ReportPeriod,
                                start: Date, calendar: Calendar) -> CashFlowReport {
        let previous = shift(start, by: -1, period: period, calendar: calendar)
        let end = shift(start, by: 1, period: period, calendar: calendar)
        var ranges: [Range<Date>] = []
        var cursor = start
        while cursor < end {
            let next = calendar.date(byAdding: period == .month ? .day : .month,
                                     value: period == .month ? 7 : 1, to: cursor) ?? end
            let boundary = next > cursor ? min(next, end) : end
            ranges.append(cursor..<boundary)
            cursor = boundary
        }

        var totals = Totals()
        var prior: Totals?
        var parts = Array(repeating: Totals(), count: ranges.count)
        var reviews = 0
        var duplicates = 0
        for item in items where item.date >= previous && item.date < end {
            if item.date >= start {
                if item.needsReview { reviews += 1 }
                if item.possibleDuplicate { duplicates += 1 }
            }
            guard item.countsInTotals, let amount = item.amount, let direction = item.direction else { continue }
            if item.date < start {
                if prior == nil { prior = Totals() }
                prior?.add(amount, direction)
            } else if let index = ranges.firstIndex(where: { $0.contains(item.date) }) {
                totals.add(amount, direction)
                parts[index].add(amount, direction)
            }
        }
        let buckets = zip(ranges, parts).map { range, part in
            ReportBucket(start: range.lowerBound, end: range.upperBound,
                         incoming: part.incoming, outgoing: part.outgoing)
        }
        return CashFlowReport(start: start, end: end, incoming: totals.incoming, outgoing: totals.outgoing,
                              previousOutgoing: prior?.outgoing, buckets: buckets,
                              reviewCount: reviews, duplicateCount: duplicates)
    }

    public static func dailyBuckets<ID>(_ items: [LedgerItem<ID>], month start: Date,
                                        calendar: Calendar) -> [ReportBucket] {
        let monthStart = Ledger.month(of: start, calendar: calendar)
        let end = shift(monthStart, by: 1, period: .month, calendar: calendar)
        var ranges: [Range<Date>] = []
        var cursor = monthStart
        while cursor < end {
            let next = calendar.date(byAdding: .day, value: 1, to: cursor) ?? end
            let boundary = next > cursor ? min(next, end) : end
            ranges.append(cursor..<boundary)
            cursor = boundary
        }
        var parts = Array(repeating: Totals(), count: ranges.count)
        for item in items where item.date >= monthStart && item.date < end {
            guard item.countsInTotals, let amount = item.amount, let direction = item.direction else { continue }
            if let index = ranges.firstIndex(where: { $0.contains(item.date) }) {
                parts[index].add(amount, direction)
            }
        }
        return zip(ranges, parts).map { range, part in
            ReportBucket(start: range.lowerBound, end: range.upperBound,
                         incoming: part.incoming, outgoing: part.outgoing)
        }
    }

    public static func largestOutgoing<ID>(_ items: [LedgerItem<ID>], from start: Date,
                                           to end: Date, limit: Int) -> [ID] {
        guard limit > 0 else { return [] }
        return items.filter {
            $0.date >= start && $0.date < end && $0.countsInTotals
                && $0.direction == .outgoing && $0.amount != nil
        }.sorted {
            if $0.amount == $1.amount { return $0.date > $1.date }
            return ($0.amount ?? 0) > ($1.amount ?? 0)
        }.prefix(limit).map(\.id)
    }
}
