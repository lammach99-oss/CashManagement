import Foundation

public enum Transfer: String {
    case payDebt = "Trả nợ"
    case borrow = "Vay thêm"
    case lend = "Cho vay"
    case collect = "Thu nợ"
    case betweenCards = "Chuyển giữa các thẻ"
}

public struct LedgerItem<ID: Hashable> {
    public let id: ID
    public let date: Date
    public let direction: Direction?
    public let amount: Int64?
    public let needsReview: Bool
    public let possibleDuplicate: Bool
    public let categoryID: String?
    let categoryName: String?
    public let transfer: Transfer?
    public var isTransfer: Bool { transfer != nil }

    private let creditKind: CreditKind?

    public var isCounted: Bool {
        !needsReview && !possibleDuplicate && !isTransfer && amount != nil && direction != nil
    }

    public var isRefund: Bool {
        isCounted && direction == .incoming
            && (categoryID == "hoan-tien" || (categoryID == nil && creditKind == .card))
    }

    public init(id: ID, date: Date, direction: Direction?, amount: Int64?, needsReview: Bool,
                possibleDuplicate: Bool, categoryID: String? = nil, transfer: Transfer? = nil,
                creditKind: CreditKind? = nil, categoryName: String? = nil) {
        self.id = id
        self.date = date
        self.direction = direction
        self.amount = amount
        self.needsReview = needsReview
        self.possibleDuplicate = possibleDuplicate
        self.categoryID = transfer == .betweenCards ? nil : categoryID
        self.categoryName = transfer == .betweenCards ? nil : categoryName
        self.transfer = transfer
        self.creditKind = creditKind
    }
}

public struct LedgerDay<ID: Hashable> {
    public let day: Date
    public let ids: [ID]
    public let net: Int64?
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

    public static func summary<ID>(_ items: [LedgerItem<ID>], month: Date, calendar: Calendar) -> PeriodTotals {
        let start = self.month(of: month, calendar: calendar)
        return PeriodFigures(items, period: .month, start: start, calendar: calendar).totals
    }

    public static func days<ID>(_ items: [LedgerItem<ID>], calendar: Calendar) -> [LedgerDay<ID>] {
        let newestFirst = items.sorted { $0.date > $1.date }
        let groups = Dictionary(grouping: newestFirst) { calendar.startOfDay(for: $0.date) }
        return groups.sorted { $0.key > $1.key }.map { day, rows in
            let totals = PeriodTotals(rows)
            return LedgerDay(day: day, ids: rows.map(\.id), net: totals.hasCountedItems ? totals.net : nil)
        }
    }
}
