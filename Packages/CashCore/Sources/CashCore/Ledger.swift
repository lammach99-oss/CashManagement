import Foundation

public enum Transfer: String {
    case payDebt = "Trả nợ"
    case borrow = "Vay thêm"
    case lend = "Cho vay"
    case collect = "Thu nợ"
}

public struct LedgerItem<ID: Hashable> {
    public let id: ID
    public let date: Date
    public let direction: Direction?
    public let amount: Int64?
    public let needsReview: Bool
    public let possibleDuplicate: Bool
    public let categoryID: String?
    public let transfer: Transfer?
    public var isTransfer: Bool { transfer != nil }

    var countsInTotals: Bool { !needsReview && !possibleDuplicate && !isTransfer }

    public init(id: ID, date: Date, direction: Direction?, amount: Int64?, needsReview: Bool,
                possibleDuplicate: Bool, categoryID: String? = nil, transfer: Transfer? = nil) {
        self.id = id
        self.date = date
        self.direction = direction
        self.amount = amount
        self.needsReview = needsReview
        self.possibleDuplicate = possibleDuplicate
        self.categoryID = categoryID
        self.transfer = transfer
    }
}

public struct MonthSummary: Equatable {
    public let incoming: Int64
    public let outgoing: Int64
    public let reviewCount: Int
    public let duplicateCount: Int
}

public struct LedgerDay<ID: Hashable> {
    public let day: Date
    public let ids: [ID]
}

public enum Ledger {
    public static func month(of date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
    }

    public static func months(_ dates: [Date], now: Date, calendar: Calendar) -> [Date] {
        var starts = Set(dates.map { month(of: $0, calendar: calendar) })
        starts.insert(month(of: now, calendar: calendar))
        return starts.sorted(by: >)
    }

    public static func summary<ID>(_ items: [LedgerItem<ID>], month: Date, calendar: Calendar) -> MonthSummary {
        var incoming: Int64 = 0
        var outgoing: Int64 = 0
        var reviews = 0
        var duplicates = 0
        for item in items where calendar.isDate(item.date, equalTo: month, toGranularity: .month) {
            if item.needsReview { reviews += 1 }
            if item.possibleDuplicate { duplicates += 1 }
            guard item.countsInTotals, let direction = item.direction, let amount = item.amount else { continue }
            switch direction {
            case .incoming: incoming = adding(incoming, amount)
            case .outgoing: outgoing = adding(outgoing, amount)
            }
        }
        return MonthSummary(incoming: incoming, outgoing: outgoing, reviewCount: reviews, duplicateCount: duplicates)
    }

    private static func adding(_ total: Int64, _ amount: Int64) -> Int64 {
        let (sum, overflow) = total.addingReportingOverflow(amount)
        return overflow ? (amount < 0 ? .min : .max) : sum
    }

    public static func days<ID>(_ items: [LedgerItem<ID>], calendar: Calendar) -> [LedgerDay<ID>] {
        let newestFirst = items.sorted { $0.date > $1.date }
        let groups = Dictionary(grouping: newestFirst) { calendar.startOfDay(for: $0.date) }
        return groups.sorted { $0.key > $1.key }.map { LedgerDay(day: $0.key, ids: $0.value.map(\.id)) }
    }
}
