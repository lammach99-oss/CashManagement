import Foundation

public enum WalletPreview: Equatable {
    case remaining(Int64)
    case missing(Int64)
    case owed(Int64)
}

public struct WalletBalance {
    public let anchor: Date
    public let entryCount: Int
    private let total: Int128
    public let updatedAt: Date?
    public var isNegative: Bool { total < 0 }
    public var amount: Int64 { Int64(clamping: max(0, total)) }

    /// A matched posting is already reflected in the bank reading, even if typed later.
    public static func postingDate(_ entered: Date, coveredAt: Date?) -> Date {
        min(entered, coveredAt ?? entered)
    }

    /// Exclude the entry being edited. Clamp only after adding all surviving deltas.
    public init(typed: Int64 = 0, updatedAt: Date? = nil, bank: BankBalance? = nil,
                entries: [(Date, Int64)]) {
        var date = updatedAt
        var sum = Int128(date == nil ? 0 : typed)
        if let bank, bank.date >= (date ?? .distantPast) {
            date = bank.date
            sum = Int128(bank.amount)
        }
        let boundary = date ?? .distantPast
        anchor = boundary
        var count = 0
        for (entered, delta) in entries where entered > boundary {
            if delta != 0 { count += 1 }
            sum += Int128(delta)
            date = max(date ?? .distantPast, entered)
        }
        entryCount = count
        total = sum
        self.updatedAt = date
    }

    public func posting(_ value: Int64, _ direction: Direction, at date: Date, coveredAt: Date? = nil)
        -> (delta: Int64, preview: WalletPreview?)? {
        guard value > 0 else { return nil }
        if let coveredAt, coveredAt <= anchor {
            return (direction == .incoming ? value : -value, .remaining(amount))
        }
        guard date > anchor else { return (direction == .incoming ? value : -value, nil) }
        let delta = direction == .incoming ? value : -min(value, amount)
        let result = total + Int128(delta)
        guard let remaining = Int64(exactly: max(0, result)) else { return nil }
        let missing = direction == .outgoing ? value + delta : Int64(clamping: max(0, -result))
        let preview: WalletPreview = missing > 0 ? .missing(missing) : .remaining(remaining)
        return (delta, preview)
    }
}
