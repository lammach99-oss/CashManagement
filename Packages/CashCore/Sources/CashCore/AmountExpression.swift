/// Keypad calculator for whole đồng amounts, e.g. 85.000 × 2 + 10.000.
public struct AmountExpression: Equatable {
    public enum Operation: CaseIterable {
        case add, subtract, multiply, divide

        public var symbol: String {
            switch self {
            case .add: return "+"
            case .subtract: return "−"
            case .multiply: return "×"
            case .divide: return "÷"
            }
        }
    }

    public enum Problem: Equatable { case divisionByZero, negative, tooLarge }

    // There is always one more entry than operations. Only the last may be empty.
    private var entries = [AmountEntry()]
    private var operations: [Operation] = []

    public init(_ value: Int64? = nil) {
        guard let value, (0...Portfolio.maximumAmount).contains(value) else { return }
        for digit in String(value) { append(String(digit)) }
    }

    public mutating func append(_ key: String) {
        entries[operations.count].append(key)
    }

    public mutating func append(_ operation: Operation) {
        if entries[operations.count].value == nil {
            guard !operations.isEmpty else { return }
            operations[operations.count - 1] = operation
        } else if operations.count < 11 {
            operations.append(operation)
            entries.append(AmountEntry())
        }
    }

    /// False once the twelfth number is being typed, and before the first digit.
    public var canAppendOperation: Bool {
        entries[operations.count].value == nil ? !operations.isEmpty : operations.count < 11
    }

    public mutating func deleteLast() {
        if entries[operations.count].value == nil && !operations.isEmpty {
            entries.removeLast()
            operations.removeLast()
        } else {
            entries[operations.count].deleteLast()
        }
    }

    public mutating func clear() {
        self = AmountExpression()
    }

    public var isCalculation: Bool { !operations.isEmpty }
    public var hasPendingOperation: Bool { isCalculation && entries[operations.count].value == nil }

    public func text(_ format: (Int64) -> String) -> String {
        var parts: [String] = []
        for (index, entry) in entries.enumerated() {
            if index > 0 { parts.append(operations[index - 1].symbol) }
            if let number = entry.value { parts.append(format(number)) }
        }
        return parts.joined(separator: " ")
    }

    public var value: Int64? { evaluation.value }
    public var problem: Problem? { evaluation.problem }

    private var evaluation: (value: Int64?, problem: Problem?) {
        guard let first = entries[0].value, entries.count > 1 else { return (entries[0].value, nil) }

        // (sum + term) / denominator. Only the current term participates in × and ÷.
        var denominator = Wide(digits: [1])
        var sum = Wide()
        var term = denominator * first
        for (operation, entry) in zip(operations, entries.dropFirst()) {
            guard let number = entry.value else { break }
            switch operation {
            case .add, .subtract:
                sum = sum.adding(term)
                term = denominator * (operation == .add ? number : -number)
            case .multiply:
                term = term * number
            case .divide:
                guard number != 0 else { return (nil, .divisionByZero) }
                sum = sum * number
                denominator = denominator * number
            }
        }

        let numerator = sum.adding(term)
        guard !numerator.isNegative else { return (nil, .negative) }

        // The rounded result is at least n exactly when 2 * numerator >= (2n - 1) * denominator.
        let twice = numerator * 2
        var low: Int64 = 0
        var high = Portfolio.maximumAmount + 1
        while low < high {
            let mid = (low + high + 1) / 2
            if twice.adding(denominator, times: 1 - 2 * mid).isNegative {
                high = mid - 1
            } else {
                low = mid
            }
        }
        guard low <= Portfolio.maximumAmount else { return (nil, .tooLarge) }
        return (low, nil)
    }
}

// Twelve factors can exceed Int128. Signed base-million digits, least significant
// first, keep each multiply-add below 2.1 × 10^18 even for the rounding comparison.
private struct Wide {
    var digits: [Int64] = []

    var isNegative: Bool {
        (digits.last(where: { $0 != 0 }) ?? 0) < 0
    }

    static func * (lhs: Wide, rhs: Int64) -> Wide {
        Wide().adding(lhs, times: rhs)
    }

    func adding(_ other: Wide, times factor: Int64 = 1) -> Wide {
        var result = Wide()
        var carry: Int64 = 0
        var index = 0
        while index < digits.count || index < other.digits.count || carry != 0 {
            if index < digits.count { carry += digits[index] }
            if index < other.digits.count { carry += other.digits[index] * factor }
            result.digits.append(carry % 1_000_000)
            carry /= 1_000_000
            index += 1
        }
        return result
    }
}
