import Foundation

public struct BalanceReading {
    public let account: String?
    public let balance: Int64
    public let date: Date
    private let amount: Int64?

    public init(account: String?, balance: Int64, date: Date, amount: Int64? = nil) {
        self.amount = amount
        self.account = account
        self.balance = balance
        self.date = date
    }

    fileprivate func finalBalance(in readings: [Self]) -> Int64 {
        guard let account, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return balance }
        let recent = readings.filter { date.timeIntervalSince($0.date) <= MissingNotices.reorderWindow }
        let ends = recent.indices.filter { i in
            !recent.indices.contains { j in
                guard i != j, let amount = recent[j].amount else { return false }
                return Int128(recent[i].balance) + Int128(amount) == Int128(recent[j].balance)
            }
        }
        return ends.count == 1 ? recent[ends[0]].balance : balance
    }
}

public struct BankBalance: Equatable {
    public let amount: Int64
    public let date: Date
}

public enum EntryMode: CaseIterable {
    case set, add, subtract
}

public enum Portfolio {
    public static let maximumAmount: Int64 = 999_999_999_999

    /// Saturating sum. Even Int.max elements of Int64 fit in the wide accumulator.
    public static func total(_ amounts: [Int64]) -> Int64 {
        Int64(clamping: amounts.reduce(Int128(0)) { $0 + Int128($1) })
    }

    /// Allocate whole percentages using exact remainders, even if the sum exceeds Int64.max.
    public static func percents(_ amounts: [Int64]) -> [Int] {
        let weights = amounts.map { Int128(max(0, $0)) }
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return Array(repeating: 0, count: amounts.count) }

        let shares = weights.map { ($0 * 100).quotientAndRemainder(dividingBy: sum) }
        var result = shares.map { Int($0.quotient) }
        // Stable sort preserves input order for equal remainders.
        let order = shares.indices.sorted { shares[$0].remainder > shares[$1].remainder }
        for index in order.prefix(100 - result.reduce(0, +)) {
            result[index] += 1
        }
        return result
    }

    public static func bankDays(_ readings: [BalanceReading], calendar: Calendar) -> [BankBalance] {
        let days = Dictionary(grouping: readings) { calendar.startOfDay(for: $0.date) }
        var latest = [String?: [BalanceReading]]()
        return days.keys.sorted().compactMap { day in
            for (account, group) in Dictionary(grouping: days[day] ?? [], by: \.account) {
                guard let last = group.map(\.date).max() else { continue }
                // Keep the entire final burst, even across midnight.
                latest[account] = ((latest[account] ?? []) + group).filter {
                    last.timeIntervalSince($0.date) <= MissingNotices.reorderWindow
                }
            }
            guard let total = bankBalance(latest.values.flatMap { $0 }) else { return nil }
            return BankBalance(amount: total.amount, date: day)
        }
    }

    /// Use anonymous readings only if there are no known accounts.
    public static func bankBalance(_ readings: [BalanceReading]) -> BankBalance? {
        let accounts = Dictionary(grouping: readings, by: \.account)
        let balances: [BankBalance] = accounts.compactMap { account, group in
            guard account != nil, let latest = group.max(by: { $0.date < $1.date }) else { return nil }
            // The latest receipt still covers all postings in the burst.
            return BankBalance(amount: latest.finalBalance(in: group), date: latest.date)
        }
        if let date = balances.map(\.date).max() {
            return BankBalance(amount: total(balances.map(\.amount)), date: date)
        }
        guard let newest = readings.max(by: { $0.date < $1.date }) else { return nil }
        return BankBalance(amount: newest.balance, date: newest.date)
    }

    public static func result(current: Int64, entry: Int64, mode: EntryMode) -> Int64? {
        guard entry >= 0 else { return nil }
        let amount: Int128
        switch mode {
        case .set: amount = Int128(entry)
        case .add: amount = Int128(current) + Int128(entry)
        case .subtract: amount = Int128(current) - Int128(entry)
        }
        guard amount >= 0, amount <= Int128(maximumAmount) else { return nil }
        return Int64(amount)
    }
}

/// An untouched keypad has no value. Typing zero is an explicit entry.
public struct AmountEntry: Equatable {
    public private(set) var value: Int64?

    public init() {}

    public mutating func append(_ key: String) {
        guard key == "000" || key.utf8.count == 1, let digit = Int64(key) else { return }
        // At most 12 existing digits plus three new ones fit comfortably in Int64.
        let next = (value ?? 0) * (key == "000" ? 1_000 : 10) + digit
        if next <= Portfolio.maximumAmount { value = next }
    }

    public mutating func deleteLast() {
        guard let value else { return }
        self.value = value < 10 ? nil : value / 10
    }
}
