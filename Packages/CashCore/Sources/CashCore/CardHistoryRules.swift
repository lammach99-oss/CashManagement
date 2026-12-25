import Foundation

public enum CardHistoryRules {
    public static func includes<ID: Equatable>(card: ID, automatic: Bool, wallet: ID?,
                                                source: BankSource?, credit: CreditKind?, transfer: Transfer?) -> Bool {
        if wallet == card { return true }
        guard automatic, source?.profile.feedsAutomatic == true else { return false }
        // A bank payment linked to a credit card is a transfer. A purchase uses credit alone.
        return wallet != nil || credit != .card || transfer != nil
    }

    /// The input contains the whole current month and at least one extra match if more exist.
    public static func page<Row, ID: Hashable & Comparable>(
        _ rows: [Row], limit: Int, now: Date, calendar: Calendar, item: (Row) -> LedgerItem<ID>
    ) -> (entries: [Row], hasMore: Bool, month: PeriodTotals) {
        let matches = rows.map { (row: $0, item: item($0)) }
        let month = Ledger.summary(matches.map { $0.item }, month: now, calendar: calendar)
        let ordered = matches.sorted { left, right in
            if left.item.date == right.item.date { return left.item.id < right.item.id }
            return left.item.date > right.item.date
        }
        let count = max(0, limit)
        return (ordered.prefix(count).map { $0.row }, ordered.count > count, month)
    }
}
