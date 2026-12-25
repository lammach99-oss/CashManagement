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

    public static func canMatch(credit: CreditKind?, transfer: Transfer?) -> Bool {
        credit != .card || transfer != nil
    }

    public static func compatible(_ entry: String?, _ notice: String?) -> Bool {
        entry == nil || notice == nil || entry == notice
    }

    public struct Manual {
        let date: Date
        let creditID: String?

        public init(_ date: Date, creditID: String? = nil) {
            self.date = date
            self.creditID = creditID
        }
    }

    public struct Bank {
        let notice: BankNotice
        let balance: Int64?
        let group: String?
        let arrivedAt: Date
        let countedByUser: Bool
        let legacyRepeat: Bool
        let creditID: String?
        let hasTransfer: Bool

        public init(_ notice: BankNotice, balance: Int64?, group: String?,
                    arrivedAt: Date? = nil, countedByUser: Bool = false, legacyRepeat: Bool = false,
                    creditID: String? = nil, hasTransfer: Bool = false) {
            self.notice = notice
            self.balance = balance
            self.group = group
            self.arrivedAt = arrivedAt ?? notice.receivedAt
            self.countedByUser = countedByUser
            self.legacyRepeat = legacyRepeat
            self.creditID = creditID
            self.hasTransfer = hasTransfer
        }
    }

    public struct Decision {
        public let group: String
        public let receivedAt: Date
        fileprivate let isRepeat: Bool
        public fileprivate(set) var matchedEntry: Int?
        public var matchesEntry: Bool { matchedEntry != nil }
        public fileprivate(set) var coveredEntry: Int?
        fileprivate var promoted = false

        public func inheritsLink(hasOwn: Bool) -> Bool { promoted && !hasOwn }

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
               // A 1.2 flag can be the only surviving evidence of a deleted neighbour.
               bank.legacyRepeat || bank.arrivedAt.timeIntervalSince(banks[last].arrivedAt) <= window {
                let a = root(i), b = root(last)
                parent[a] = b
            }
        }
        return Array(Dictionary(grouping: order, by: root).values)
    }

    /// One amount and direction. Deleted and user-counted rows link repeats but never match entries.
    public static func recount(_ banks: [Bank], manual: [Date], deleting: Int? = nil) -> [Decision] {
        recount(banks, entries: manual.map { Manual($0) }, deleting: deleting)
    }

    public static func recount(_ banks: [Bank], entries: [Manual], deleting: Int? = nil) -> [Decision] {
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
            if let original {
                result[original].promoted = deleting != nil && members.first(where: { !banks[$0].countedByUser }) == deleting
                originals.append(original)
            }
        }

        // A successor may have inherited an earlier date. Keep blocked entries
        // available to later notices until they fall outside the time window.
        originals.sort {
            let a = result[$0].receivedAt, b = result[$1].receivedAt
            return a == b ? $0 < $1 : a < b
        }
        let order = entries.indices.sorted { entries[$0].date < entries[$1].date }
        var used = Set<Int>()
        var start = 0
        for i in originals {
            let date = result[i].receivedAt
            while start < order.count && (used.contains(order[start]) ||
                date.timeIntervalSince(entries[order[start]].date) > manualWindow) { start += 1 }
            var creditID = banks[i].creditID
            if let deleting, result[i].inheritsLink(hasOwn: creditID != nil || banks[i].hasTransfer) {
                creditID = banks[deleting].creditID
            }
            for j in order.dropFirst(start) {
                if entries[j].date.timeIntervalSince(date) > manualWindow { break }
                guard !used.contains(j), compatible(entries[j].creditID, creditID) else { continue }
                used.insert(j)
                result[i].matchedEntry = j
                if banks[i].balance != nil && banks[i].notice.source == .techcombank {
                    result[i].coveredEntry = j
                }
                break
            }
        }
        return result
    }
}
