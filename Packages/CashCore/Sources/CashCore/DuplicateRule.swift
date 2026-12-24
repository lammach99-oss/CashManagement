import Foundation

public enum DuplicateRule {
    public static let window: TimeInterval = 10 * 60
    public static let manualWindow: TimeInterval = 24 * 60 * 60

    public static func matches(_ notice: BankNotice, previous: BankNotice, parsedBalance: Int64?) -> Bool {
        parsedBalance != nil
            && abs(notice.receivedAt.timeIntervalSince(previous.receivedAt)) <= window
            && content(notice) == content(previous)
    }

    private static func content(_ notice: BankNotice) -> [String] {
        [notice.source.rawValue, notice.title, notice.subtitle, notice.body]
    }

    public struct Bank {
        let notice: BankNotice
        let balance: Int64?
        let group: String?
        let arrivedAt: Date
        let countedByUser: Bool

        public init(_ notice: BankNotice, balance: Int64?, group: String?,
                    arrivedAt: Date? = nil, countedByUser: Bool = false) {
            self.notice = notice
            self.balance = balance
            self.group = group
            self.arrivedAt = arrivedAt ?? notice.receivedAt
            self.countedByUser = countedByUser
        }
    }

    public struct Decision {
        public let group: String
        public let receivedAt: Date
        fileprivate let isRepeat: Bool
        public fileprivate(set) var matchesEntry = false
        public var possibleDuplicate: Bool { isRepeat || matchesEntry }
    }

    // Join both kinds of links before choosing originals. A late arrival can bridge
    // stored groups, and a stored group can span a deleted neighbour.
    private static func chains(_ banks: [Bank]) -> [[Int]] {
        let order = banks.indices.sorted { banks[$0].arrivedAt < banks[$1].arrivedAt }
        var parent = Array(banks.indices)
        func root(_ index: Int) -> Int {
            var i = index
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        var stored = [String: Int]()
        var previous = [[String]: Int]()
        for i in order {
            let bank = banks[i]
            if let group = bank.group, let last = stored.updateValue(i, forKey: group) {
                parent[i] = root(last)
            }
            guard bank.balance != nil else { continue }
            if let last = previous.updateValue(i, forKey: content(bank.notice)),
               bank.arrivedAt.timeIntervalSince(banks[last].arrivedAt) <= window {
                let a = root(i), b = root(last)
                parent[a] = b
            }
        }
        return Array(Dictionary(grouping: order, by: root).values)
    }

    /// One amount and direction. Deleted and user-counted rows link repeats but never match entries.
    public static func recount(_ banks: [Bank], manual: [Date], deleting: Int? = nil) -> [Decision] {
        var result = banks.map { Decision(group: "", receivedAt: $0.notice.receivedAt, isRepeat: false) }
        var originals = [Int]()
        for members in chains(banks) {
            let group = members.compactMap { banks[$0].group }.first ?? UUID().uuidString
            guard let first = members.map({ banks[$0].notice.receivedAt }).min() else { continue }
            let original = members.first { $0 != deleting && !banks[$0].countedByUser }
            // Keep the earliest reading on the first survivor even if overridden.
            // A temporary original displaced by a delayed notice reverts to its arrival.
            let survivor = members.first { $0 != deleting }
            for i in members {
                let date = i == original || i == survivor ? first : banks[i].arrivedAt
                result[i] = Decision(group: group, receivedAt: date, isRepeat: i != original && !banks[i].countedByUser)
            }
            if let original { originals.append(original) }
        }

        // A successor may have inherited an earlier date. Pair the earliest compatible
        // rows, skipping only a side too early to match any remaining row on the other.
        originals.sort {
            let a = result[$0].receivedAt, b = result[$1].receivedAt
            return a == b ? $0 < $1 : a < b
        }
        let entries = manual.sorted()
        var j = 0
        for i in originals {
            let date = result[i].receivedAt
            while j < entries.count && date.timeIntervalSince(entries[j]) > manualWindow { j += 1 }
            guard j < entries.count else { break }
            if entries[j].timeIntervalSince(date) <= manualWindow {
                result[i].matchesEntry = true
                j += 1
            }
        }
        return result
    }
}
