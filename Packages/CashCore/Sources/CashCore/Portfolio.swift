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

    fileprivate func effectiveBalance(after earlier: Self?) -> Int64 {
        guard let earlier, let amount, let priorAmount = earlier.amount,
              let account, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              date.timeIntervalSince(earlier.date) <= MissingNotices.reorderWindow,
              Int128(earlier.balance) + Int128(amount) != Int128(balance),
              Int128(balance) + Int128(priorAmount) == Int128(earlier.balance) else { return balance }
        return earlier.balance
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

    /// Use anonymous readings only if there are no known accounts.
    public static func bankBalance(_ readings: [BalanceReading]) -> BankBalance? {
        var latest: [String: BalanceReading] = [:]
        var previous: [String: BalanceReading] = [:]
        for reading in readings {
            guard let account = reading.account else { continue }
            if let last = latest[account], last.date >= reading.date {
                if let prior = previous[account], prior.date >= reading.date { continue }
                previous[account] = reading
            } else {
                previous[account] = latest[account]
                latest[account] = reading
            }
        }
        if let date = latest.values.map(\.date).max() {
            // Reordering changes the amount, while the latest receipt still covers both postings.
            let amounts = latest.map { account, last in last.effectiveBalance(after: previous[account]) }
            return BankBalance(amount: total(amounts), date: date)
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
