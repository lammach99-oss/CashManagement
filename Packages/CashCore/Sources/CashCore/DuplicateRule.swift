import Foundation

public enum DuplicateRule {
    public static let window: TimeInterval = 10 * 60
    public static let manualWindow: TimeInterval = 24 * 60 * 60

    public static func matches(_ notice: BankNotice, previous: BankNotice, parsedBalance: Int64?) -> Bool {
        parsedBalance != nil
            && abs(notice.receivedAt.timeIntervalSince(previous.receivedAt)) <= window
            && notice.source == previous.source
            && notice.title == previous.title
            && notice.subtitle == previous.subtitle
            && notice.body == previous.body
    }

    public struct Bank {
        let notice: BankNotice
        let balance: Int64?
        let group: String
        let needsGroup: Bool

        public init(_ notice: BankNotice, balance: Int64?, group: String?) {
            self.notice = notice
            self.balance = balance
            self.group = group ?? UUID().uuidString
            needsGroup = group == nil
        }
    }

    public struct Decision {
        public let group: String
        public let receivedAt: Date
        fileprivate let isRepeat: Bool
        public fileprivate(set) var matchesEntry = false
        public var possibleDuplicate: Bool { isRepeat || matchesEntry }
    }

    /// One amount and direction. Return decisions in input order, ignoring the deleted row for matching.
    public static func recount(_ banks: [Bank], manual: [Date], deleting: Int? = nil) -> [Decision] {
        let order = banks.indices.sorted { banks[$0].notice.receivedAt < banks[$1].notice.receivedAt }
        var previous = [[String]: Int]()
        var first = [String: Date]()
        var seen = Set<String>()
        var result = banks.map { Decision(group: $0.group, receivedAt: $0.notice.receivedAt, isRepeat: false) }
        var originals = [Int]()
        for i in order {
            let bank = banks[i], notice = bank.notice
            let key = [notice.source.rawValue, notice.title, notice.subtitle, notice.body]
            var group = result[i].group
            if bank.needsGroup, let last = previous[key],
               matches(notice, previous: banks[last].notice, parsedBalance: bank.balance) {
                group = result[last].group
            }
            previous[key] = i
            // Keep the first timestamp even when the original is being deleted.
            if first[group] == nil { first[group] = notice.receivedAt }
            let original = i != deleting && seen.insert(group).inserted
            let date = original ? first[group] ?? notice.receivedAt : notice.receivedAt
            result[i] = Decision(group: group, receivedAt: date, isRepeat: !original)
            if original { originals.append(i) }
        }

        // A successor may have inherited an earlier date. Pair the earliest compatible
        // rows, skipping only a side too early to match any remaining row on the other.
        originals.sort { result[$0].receivedAt < result[$1].receivedAt }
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
