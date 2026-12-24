import Foundation

public enum DuplicateRule {
    public static let window: TimeInterval = 10 * 60
    public static let manualWindow: TimeInterval = 24 * 60 * 60

    public static func manualMatch(date: Date, amount: Int64, direction: Direction,
                                   otherDate: Date, otherAmount: Int64?, otherDirection: Direction?) -> Bool {
        amount == otherAmount && direction == otherDirection
            && abs(date.timeIntervalSince(otherDate)) <= manualWindow
    }

    public static func matches(_ notice: BankNotice, previous: BankNotice, parsedBalance: Int64?) -> Bool {
        parsedBalance != nil
            && abs(notice.receivedAt.timeIntervalSince(previous.receivedAt)) <= window
            && notice.source == previous.source
            && notice.title == previous.title
            && notice.subtitle == previous.subtitle
            && notice.body == previous.body
    }

    public struct Candidate<ID: Hashable> {
        public let id: ID
        public let notice: BankNotice
        public let balance: Int64?
        public let isFlagged: Bool

        public init(id: ID, notice: BankNotice, balance: Int64?, isFlagged: Bool) {
            self.id = id
            self.notice = notice
            self.balance = balance
            self.isFlagged = isFlagged
        }
    }

    /// The flagged candidate to count again after `deleted` is removed, or nil when nothing has to change.
    public static func promoted<ID>(afterDeleting deleted: Candidate<ID>, among remaining: [Candidate<ID>]) -> ID? {
        guard !deleted.isFlagged, deleted.balance != nil else { return nil }

        var earliest: Candidate<ID>?
        for candidate in remaining where candidate.id != deleted.id {
            guard matches(candidate.notice, previous: deleted.notice, parsedBalance: candidate.balance) else { continue }
            guard candidate.isFlagged else { return nil }
            if let earliest, earliest.notice.receivedAt <= candidate.notice.receivedAt { continue }
            earliest = candidate
        }
        return earliest?.id
    }
}
