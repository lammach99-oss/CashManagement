import Foundation

/// The preview and the committed change use the same delta, including partial debits.
public struct CardEffect {
    public let balance: Int64
    public let delta: Int64
    public let notEnough: Bool

    public init?(balance: Int64, amount: Int64, direction: Direction, replacing previous: Int64 = 0) {
        guard balance >= 0, amount > 0 else { return nil }
        // Undo and replace together. Later spending can make the intermediate balance negative.
        let original = Int128(balance) - Int128(previous)
        let result = original + Int128(direction == .incoming ? amount : -amount)
        guard let final = Int64(exactly: max(0, result)),
              let applied = Int64(exactly: Int128(final) - original) else { return nil }
        self.balance = final
        delta = applied
        notEnough = result < 0
    }

    public static func corrected(since applied: Date, typedAt: Date?, bankAt: Date?) -> Bool {
        max(typedAt ?? .distantPast, bankAt ?? .distantPast) >= applied
    }

    /// nil means a later authoritative balance superseded this effect.
    public static func undo(_ delta: Int64, balance: Int64, corrected: Bool) -> Int64? {
        guard !corrected else { return nil }
        return max(0, Int64(clamping: Int128(balance) - Int128(delta)))
    }
}
