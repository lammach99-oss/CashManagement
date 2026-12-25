import CashCore
import Foundation
import SwiftData

@MainActor
enum NetWorth {
    static func load(range: NetWorthSeries.Range, in context: ModelContext) throws -> NetWorthSeries {
        let days = try context.fetch(FetchDescriptor<DailyTotal>(sortBy: [SortDescriptor(\.day)]))
        let rows: [NetWorthSeries.Day] = days.map {
            ($0.day, CreditTotals(debts: $0.debts, lent: $0.lent, assets: $0.assets, overpaid: $0.overpaid))
        }
        return NetWorthSeries(rows, range: range, today: Date(), calendar: LedgerFormat.vietnamCalendar)
    }
}
