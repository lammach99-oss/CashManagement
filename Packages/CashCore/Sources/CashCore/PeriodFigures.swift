import Foundation

public struct PeriodTotals: Equatable {
    public let incoming: Int64
    public let outgoing: Int64
    public let refunds: Int64
    public let reviewCount: Int
    public let duplicateCount: Int
    public let hasCountedItems: Bool
    public var net: Int64 { Int64(clamping: Int128(incoming) - Int128(outgoing)) }

    init<ID>(_ rows: [LedgerItem<ID>]) {
        var income: Int128 = 0
        var purchases: Int128 = 0
        var returned: Int128 = 0
        var reviews = 0
        var duplicates = 0
        var counted = false
        for row in rows {
            if row.needsReview { reviews += 1 }
            if row.possibleDuplicate { duplicates += 1 }
            guard row.isCounted, let amount = row.amount else { continue }
            counted = true
            if row.isRefund {
                returned += Int128(amount)
            } else if row.direction == .outgoing {
                purchases += Int128(amount)
            } else {
                income += Int128(amount)
            }
        }
        // Apply the offset once per period. A refund can offset a purchase on a different day.
        let spending = purchases - returned
        outgoing = Int64(clamping: max(0, spending))
        incoming = Int64(clamping: income + max(0, -spending))
        refunds = Int64(clamping: returned)
        reviewCount = reviews
        duplicateCount = duplicates
        hasCountedItems = counted
    }
}

public struct ReportBucket: Equatable {
    public let start: Date
    public let end: Date
    public let incoming: Int64
    public let outgoing: Int64
    public let hasCountedItems: Bool
    let itemCount: Int
}

public struct CategoryTotal<ID: Hashable> {
    public let categoryID: String?
    public let amount: Int64
    public let percent: Int
    public let ids: [ID]
}

public struct SpendingComparison: Equatable {
    public let previousStart: Date
    public let days: Int?
    public let outgoing: Int64
    public let previousOutgoing: Int64
    public var difference: Int64 { outgoing - previousOutgoing }
}

public struct BudgetState: Equatable {
    public enum Level: Equatable { case ok, near, over }

    public let spent: Int64
    public let limit: Int64
    public let percent: Int
    public let level: Level

    fileprivate init?(spent: Int64, limit: Int64) {
        guard limit > 0 else { return nil }
        self.spent = spent
        self.limit = limit
        percent = Int(clamping: Int128(spent) * 100 / Int128(limit))
        level = spent > limit ? .over : percent >= 80 ? .near : .ok
    }
}

public struct PeriodFigures<ID: Hashable> {
    public let start: Date
    public let end: Date
    public let totals: PeriodTotals
    private let period: ReportPeriod
    private let calendar: Calendar
    private let items: [LedgerItem<ID>]
    private let rows: [LedgerItem<ID>]

    public init(_ items: [LedgerItem<ID>], period: ReportPeriod, start: Date, calendar: Calendar) {
        let end = Report.shift(start, by: 1, period: period, calendar: calendar)
        self.start = start
        self.end = end
        self.period = period
        self.calendar = calendar
        self.items = items
        rows = items.filter { $0.date >= start && $0.date < end }
        totals = PeriodTotals(rows)
    }

    public var chartBuckets: [ReportBucket] {
        period == .month ? series(.day, step: 1) : buckets
    }

    public var buckets: [ReportBucket] {
        period == .month ? series(.day, step: 7) : series(.month, step: 1)
    }

    private func series(_ component: Calendar.Component, step: Int) -> [ReportBucket] {
        let groups = Dictionary(grouping: rows) { row in
            (calendar.dateComponents([component], from: start, to: row.date).value(for: component) ?? 0) / step
        }
        var result: [ReportBucket] = []
        var cursor = start
        while cursor < end {
            let next = calendar.date(byAdding: component, value: step, to: cursor) ?? end
            let boundary = next > cursor ? min(next, end) : end
            let part = groups[result.count] ?? []
            let sums = PeriodTotals(part)
            result.append(ReportBucket(start: cursor, end: boundary, incoming: sums.incoming,
                                       outgoing: sums.outgoing, hasCountedItems: sums.hasCountedItems, itemCount: part.count))
            cursor = boundary
        }
        return result
    }

    private var purchases: [LedgerItem<ID>] {
        rows.filter { $0.isCounted && $0.direction == .outgoing && ($0.amount ?? 0) > 0 }
    }

    public var categories: [CategoryTotal<ID>] {
        // Refunds don't identify the original purchase or its category.
        var amounts: [String?: Int64] = [:]
        var ids: [String?: [ID]] = [:]
        var remaining = Int64.max
        for row in purchases {
            let counted = min(remaining, row.amount ?? 0)
            amounts[row.categoryID, default: 0] += counted
            ids[row.categoryID, default: []].append(row.id)
            remaining -= counted
        }
        let sorted = amounts.sorted {
            if $0.value != $1.value { return $0.value > $1.value }
            return ($0.key ?? "") < ($1.key ?? "")
        }
        let shares = Portfolio.percents(sorted.map(\.value))
        return zip(sorted, shares).map { row, share in
            CategoryTotal(categoryID: row.key, amount: row.value, percent: share, ids: ids[row.key] ?? [])
        }
    }

    public func largestOutgoing(limit: Int) -> [ID] {
        guard limit > 0 else { return [] }
        return purchases.sorted {
            if $0.amount == $1.amount { return $0.date > $1.date }
            return ($0.amount ?? 0) > ($1.amount ?? 0)
        }.prefix(limit).map(\.id)
    }

    public func budget(limit: Int64) -> BudgetState? {
        BudgetState(spent: totals.outgoing, limit: limit)
    }

    public func budget(limit: Int64, categoryID: String?) -> BudgetState? {
        let spent = categories.first { $0.categoryID == categoryID }?.amount ?? 0
        return BudgetState(spent: spent, limit: limit)
    }

    public func comparison(asOf now: Date) -> SpendingComparison? {
        guard now >= start else { return nil }
        let previous = Report.shift(start, by: -1, period: period, calendar: calendar)
        var previousEnd = start
        var current = totals
        var days: Int?
        if now < end {
            // Whole local days, today included. A shorter previous period counts in full.
            let elapsed = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day ?? 0
            if let cutoff = calendar.date(byAdding: .day, value: elapsed + 1, to: start) {
                current = PeriodTotals(rows.filter { $0.date < cutoff })
            }
            if let cutoff = calendar.date(byAdding: .day, value: elapsed + 1, to: previous), cutoff < start {
                previousEnd = cutoff
                days = elapsed + 1
            }
        }
        let prior = PeriodTotals(items.filter { $0.date >= previous && $0.date < previousEnd })
        guard prior.hasCountedItems else { return nil }
        return SpendingComparison(previousStart: previous, days: days, outgoing: current.outgoing,
                                  previousOutgoing: prior.outgoing)
    }
}
