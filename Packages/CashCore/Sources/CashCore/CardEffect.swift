import Foundation

/// The preview and the committed change use the same delta, including partial debits.
public struct CardEffect {
    public let balance: Int64
    public let shortfall: Int64
    public let delta: Int64
    public let notEnough: Bool

    public init?(balance: Int64, amount: Int64, direction: Direction, replacing previous: Int64 = 0,
                 shortfall: Int64 = 0) {
        guard balance >= 0, amount > 0 else { return nil }
        // Only a reversal repays an earlier shortfall. Replace a credit before clamping its balance.
        let original = Self.reversed(previous, balance: balance, shortfall: shortfall)
        let available = Int64(clamping: max(0, original.balance))
        let applied = direction == .incoming ? amount : -min(amount, available)
        let result = original.balance + Int128(applied)
        guard let final = Int64(exactly: max(0, result)),
              let deficit = Int64(exactly: original.shortfall + max(0, -result)) else { return nil }
        self.balance = final
        self.shortfall = deficit
        delta = applied
        notEnough = result < 0 || (direction == .outgoing && amount > available)
    }

    private static func reversed(_ delta: Int64, balance: Int64, shortfall: Int64)
        -> (balance: Int128, shortfall: Int128) {
        let repayment = min(Int128(shortfall), max(0, -Int128(delta)))
        return (Int128(balance) - Int128(delta) - repayment, Int128(shortfall) - repayment)
    }

    public static func corrected(since applied: Date, typedAt: Date?, bankAt: Date?) -> Bool {
        max(typedAt ?? .distantPast, bankAt ?? .distantPast) >= applied
    }

    /// nil means a later authoritative balance superseded this effect.
    public static func undo(_ delta: Int64, balance: Int64, shortfall: Int64 = 0, corrected: Bool)
        -> (balance: Int64, shortfall: Int64)? {
        guard !corrected else { return nil }
        let original = reversed(delta, balance: balance, shortfall: shortfall)
        return (Int64(clamping: max(0, original.balance)),
                Int64(clamping: original.shortfall + max(0, -original.balance)))
    }
}
