import Foundation

public struct BalanceReading {
    public let account: String?
    public let balance: Int64
    public let date: Date
    fileprivate let amount: Int64?

    public init(account: String?, balance: Int64, date: Date, amount: Int64? = nil) {
        self.amount = amount
        self.account = account
        self.balance = balance
        self.date = date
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

    // Maintain the possible ends of each account's receipt burst as its window advances.
    static func bankTimeline(_ readings: [BalanceReading]) -> [BankBalance] {
        var deltas = [Date: Int128]()
        let named = readings.filter { $0.account != nil }
        let first = named.map(\.date).min()
        var result = [BankBalance]()
        for row in readings.filter({ $0.account == nil }).sorted(by: { $0.date < $1.date }) {
            if let first, row.date >= first { break }
            if result.last?.date != row.date { result.append(BankBalance(amount: row.balance, date: row.date)) }
        }
        for (account, group) in Dictionary(grouping: named, by: \.account) {
            let known = account?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let rows = group.sorted { $0.date < $1.date }
            var counts = [Int64: Int](), links = [Int64: Int]()
            var ends = Set<Int64>()
            var count = 0
            func update(_ value: Int64, readings: Int = 0, outgoing: Int = 0) {
                if ends.remove(value) != nil { count -= counts[value] ?? 0 }
                counts[value, default: 0] += readings
                links[value, default: 0] += outgoing
                if links[value] == 0, let n = counts[value], n > 0 {
                    ends.insert(value)
                    count += n
                }
            }
            func adjust(_ row: BalanceReading, by delta: Int) {
                update(row.balance, readings: delta)
                if let amount = row.amount, amount != 0,
                   let source = Int64(exactly: Int128(row.balance) - Int128(amount)) {
                    update(source, outgoing: delta)
                }
            }
            var lower = 0, upper = 0
            var previous: Int64 = 0
            while upper < rows.count {
                let row = rows[upper]
                while row.date.timeIntervalSince(rows[lower].date) > MissingNotices.reorderWindow {
                    adjust(rows[lower], by: -1)
                    lower += 1
                }
                repeat {
                    adjust(rows[upper], by: 1)
                    upper += 1
                } while upper < rows.count && rows[upper].date == row.date
                let balance = known && count == 1 ? ends.first ?? row.balance : row.balance
                deltas[row.date, default: 0] += Int128(balance) - Int128(previous)
                previous = balance
            }
        }
        var sum: Int128 = 0
        for (date, delta) in deltas.sorted(by: { $0.key < $1.key }) {
            sum += delta
            result.append(BankBalance(amount: Int64(clamping: sum), date: date))
        }
        return result
    }

    /// Use anonymous readings only if there are no known accounts.
    public static func bankBalance(_ readings: [BalanceReading]) -> BankBalance? {
        let recent = Dictionary(grouping: readings, by: \.account).values.flatMap { group -> [BalanceReading] in
            guard let last = group.map(\.date).max() else { return [] }
            return group.filter { last.timeIntervalSince($0.date) <= MissingNotices.reorderWindow }
        }
        return bankTimeline(recent).last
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
