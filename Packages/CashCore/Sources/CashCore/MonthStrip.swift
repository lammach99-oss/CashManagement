public struct MonthStrip {
    public let count: Int
    public let openingDay: Int

    /// One value per calendar day. Pass nil for a past month.
    public init(outgoing: [Int64], today: Int?) {
        openingDay = today ?? outgoing.count
        let last = (outgoing.lastIndex { $0 > 0 } ?? -1) + 1
        count = min(outgoing.count, max(10, openingDay, last))
    }

    public static func shortAmount(_ amount: Int64) -> String {
        let value = amount.magnitude
        guard value >= 1_000 else { return String(value) }
        let unit: UInt64
        let suffix: String
        switch value {
        case ..<999_500: (unit, suffix) = (1_000, "k")
        case ..<999_500_000: (unit, suffix) = (1_000_000, "tr")
        default: (unit, suffix) = (1_000_000_000, " tỷ")
        }
        let step = value < 10 * unit ? unit / 10 : unit
        let rounded = (value + step / 2) / step
        guard step < unit else { return "\(rounded)\(suffix)" }
        let decimal = rounded % 10
        return String(rounded / 10) + (decimal == 0 ? "" : ",\(decimal)") + suffix
    }
}
