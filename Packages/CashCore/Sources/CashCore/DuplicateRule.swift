import Foundation

public enum DuplicateRule {
    public static let window: TimeInterval = 10 * 60

    public static func matches(_ notice: BankNotice, previous: BankNotice, parsedBalance: Int64?) -> Bool {
        parsedBalance != nil
            && abs(notice.receivedAt.timeIntervalSince(previous.receivedAt)) <= window
            && notice.source == previous.source
            && notice.title == previous.title
            && notice.subtitle == previous.subtitle
            && notice.body == previous.body
    }
}
