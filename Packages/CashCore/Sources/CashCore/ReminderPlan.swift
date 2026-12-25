import Foundation

public enum ReminderRoute: Codable, Equatable {
    case credit(String)
    case signature
    case recurring(String, day: Int)
    case report(month: Int)
    case budgets
}

public struct ReminderAlert: Equatable {
    public static let prefix = "CashManagement.reminder."
    public let identifier: String
    public let subject: String
    /// A nil date means immediate delivery.
    public let fireDate: Date?
    public let title: String
    public let body: String
    public let route: ReminderRoute
    public let actionSet: String?

    public init(key: String, subject: String, fireDate: Date?, title: String, body: String,
                route: ReminderRoute, actionSet: String? = nil) {
        identifier = Self.prefix + key
        self.subject = subject
        self.fireDate = fireDate
        self.title = title
        self.body = body
        self.route = route
        self.actionSet = actionSet
    }
}

public struct ReminderPlan {
    public static let limit = 60

    public struct Pending {
        public let identifier: String
        public let alert: ReminderAlert?

        public init(identifier: String, alert: ReminderAlert?) {
            self.identifier = identifier
            self.alert = alert
        }

        public var owned: Bool {
            identifier.hasPrefix(ReminderAlert.prefix) || identifier.hasPrefix("CashManagement.credit.")
        }
    }

    public let keep: [ReminderAlert]
    public let add: [ReminderAlert]
    public let remove: [String]

    /// Capacity includes reusable slots held by our pending requests, excluding foreign ones.
    public init(wanted: [ReminderAlert], pending: [Pending], capacity: Int) {
        let ordered = wanted.sorted { a, b in
            if a.fireDate == b.fireDate { return a.identifier < b.identifier }
            guard let left = a.fireDate else { return true }
            guard let right = b.fireDate else { return false }
            return left < right
        }
        var keys = Set<String>()
        var subjects = Set<String>()
        var immediate: [ReminderAlert] = []
        var first: [ReminderAlert] = []
        var rest: [ReminderAlert] = []
        for alert in ordered where keys.insert(alert.identifier).inserted {
            if alert.fireDate == nil {
                immediate.append(alert)
            } else if subjects.insert(alert.subject).inserted {
                first.append(alert)
            } else {
                rest.append(alert)
            }
        }

        let scheduled = (first + rest).prefix(Self.limit)
        let selected = (immediate + Array(scheduled)).prefix(max(0, capacity))
        let owned = pending.filter(\.owned)
        var current: [String: ReminderAlert] = [:]
        for request in owned { current[request.identifier] = request.alert }
        keep = selected.filter { current[$0.identifier] == $0 }
        add = selected.filter { current[$0.identifier] != $0 }
        let unchanged = Set(keep.map(\.identifier))
        remove = owned.map(\.identifier).filter { !unchanged.contains($0) }.sorted()
    }
}
