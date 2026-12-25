import Foundation

public enum MissingNotices {
    public struct Reading {
        let id: String
        let date: Date
        let amount: Int64
        let balance: Int64?
        let isRepeat: Bool

        public init(id: String, date: Date, amount: Int64, balance: Int64?, isRepeat: Bool) {
            self.id = id
            self.date = date
            self.amount = amount
            self.balance = balance
            self.isRepeat = isRepeat
        }
    }

    public struct Entry {
        let date: Date
        let amount: Int64

        public init(date: Date, amount: Int64) {
            self.date = date
            self.amount = amount
        }
    }

    public struct Gap: Equatable {
        public let previousID: String
        public let nextID: String
        public let difference: Int64
        public let key: String
    }

    /// Pass one account and its card's manual entries. The first reading establishes
    /// the balance. Without a previous balance its own amount cannot reveal a gap.
    public static func gaps(account: String?, readings: [Reading], manual: [Entry] = [],
                            ignored: Set<String> = []) -> [Gap] {
        guard let account, !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let rows = readings.filter { !$0.isRepeat && $0.balance != nil }.sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date
        }

        func gap(_ a: Reading, _ b: Reading) -> Gap? {
            guard let previous = a.balance, let next = b.balance else { return nil }
            let difference = Int128(next) - Int128(previous) - Int128(b.amount)
            guard difference != 0 else { return nil }
            let start = min(a.date, b.date), end = max(a.date, b.date)
            var sum: Int128 = 0
            for entry in manual where start < entry.date && entry.date < end {
                if Int128(entry.amount) == difference { return nil }
                sum += Int128(entry.amount)
            }
            guard sum != difference else { return nil }
            let key = [account, a.id, b.id].map { "\($0.utf8.count):\($0)" }.joined()
            return Gap(previousID: a.id, nextID: b.id, difference: Int64(clamping: difference), key: key)
        }

        let chronological = zip(rows, rows.dropFirst()).compactMap { gap($0, $1) }
        // Try continuous chains first. A burst can have many valid links and very few real gaps.
        var limit = 0
        while limit < chronological.count {
            if let best = bestChain(rows, maxGaps: limit, gap: gap) {
                return best.filter { !ignored.contains($0.key) }
            }
            if limit == chronological.count - 1 { break }
            limit = min(chronological.count - 1, 2 * limit + 1)
        }
        return chronological.filter { !ignored.contains($0.key) }
    }

    private struct Position: Hashable {
        let last: Int
        let pending: [Int]
    }

    private struct Chain {
        var gaps: [Gap] = []
        var inversions = 0

        func beats(_ other: Chain) -> Bool {
            gaps.count == other.gaps.count ? inversions < other.inversions : gaps.count < other.gaps.count
        }
    }

    // Only the last balance and the skipped readings affect the rest of a chain.
    // Merge equivalent prefixes, preserving chronological order on ties.
    private static func bestChain(_ rows: [Reading], maxGaps: Int,
                                  gap: (Reading, Reading) -> Gap?) -> [Gap]? {
        var paths = [(Position(last: -1, pending: []), Chain())]
        for depth in rows.indices {
            var next: [(Position, Chain)] = []
            var slots: [Position: Int] = [:]
            for (position, chain) in paths {
                var choices = position.pending
                let cursor = depth + choices.count
                let earliest = rows[choices.first ?? cursor].date
                for index in cursor..<rows.count {
                    if rows[index].date.timeIntervalSince(earliest) > DuplicateRule.window { break }
                    choices.append(index)
                }
                for (offset, index) in choices.enumerated() {
                    var pending = choices
                    pending.remove(at: offset)
                    let key = Position(last: index, pending: pending)
                    var candidate = chain
                    candidate.inversions += offset
                    if position.last >= 0, let missing = gap(rows[position.last], rows[index]) {
                        guard candidate.gaps.count < maxGaps else { continue }
                        candidate.gaps.append(missing)
                    }
                    if let slot = slots[key] {
                        if candidate.beats(next[slot].1) { next[slot].1 = candidate }
                    } else {
                        slots[key] = next.count
                        next.append((key, candidate))
                    }
                }
            }
            if next.isEmpty { return nil }
            paths = next
        }
        return paths.map { $0.1 }.min { $0.beats($1) }?.gaps
    }
}
