import CashCore
import Foundation
import Observation
import SwiftData
import UserNotifications

// UNUserNotificationCenter holds its delegate weakly. Install this before the first scene opens.
final class ReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        guard action != UNNotificationDismissActionIdentifier,
              let route = response.notification.request.reminderRoute else { completionHandler(); return }
        Task { @MainActor in
            defer { completionHandler() }
            Reminders.shared.handle(route, action: action)
        }
    }
}

@MainActor @Observable
final class Reminders {
    static let shared = Reminders()
    private(set) var isDenied = false
    private(set) var signatureExpiration: Date?
    var openedCredit: PersistentIdentifier?

    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var requesting = false
    @ObservationIgnored private var checkedStart = false
    private let center = UNUserNotificationCenter.current()

    private init() {
        if BackupEnvironment.demo {
            signatureExpiration = Date().addingTimeInterval(5 * 86_400)
        }
    }

    fileprivate func handle(_ route: ReminderRoute, action: String) {
        switch route {
        case .credit(let key):
            guard action == UNNotificationDefaultActionIdentifier else { return }
            let query = FetchDescriptor<StoredCredit>(predicate: #Predicate { $0.reminderID == key })
            if let credit = try? NoticeStore.container().mainContext.fetch(query).first {
                openedCredit = credit.persistentModelID
            }
        case .signature:
            break
        }
    }

    func requestPermissionIfNeeded(onStart: Bool = false) async {
        guard !BackupEnvironment.demo, !requesting, AppLock.shared.mayAnnounce,
              !onStart || !checkedStart else { return }
        requesting = true
        defer { requesting = false }
        let settings = await center.notificationSettings()
        isDenied = settings.authorizationStatus == .denied
        guard AppLock.shared.mayAnnounce else { return }
        if onStart { checkedStart = true }
        guard settings.authorizationStatus == .notDetermined else { return }
        if !onStart {
            guard let credits = try? NoticeStore.container().mainContext.fetch(FetchDescriptor<StoredCredit>()),
                  credits.contains(where: { $0.remindersOn && $0.schedule != .none }) else { return }
        }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refresh()
    }

    // Serialize replacements. The intent must be able to await even an already running refresh.
    func refresh() async {
        guard !BackupEnvironment.demo else { return }
        pending = true
        if let worker { await worker.value; return }
        let task = Task {
            while pending {
                pending = false
                await replaceRequests()
            }
            worker = nil
        }
        worker = task
        await task.value
    }

    private func replaceRequests() async {
        signatureExpiration = Self.loadExpiration()
        let settings = await center.notificationSettings()
        isDenied = settings.authorizationStatus == .denied
        let requests = await center.pendingNotificationRequests()
        let existing = requests.map(\.pendingReminder)
        let capacity = 64 - existing.filter { !$0.owned }.count
        let calendar = LedgerFormat.calendar
        var wanted: [ReminderAlert] = []
        if !isDenied && settings.authorizationStatus != .notDetermined {
            let sources = ReminderSources(now: Date(), calendar: calendar, expiration: signatureExpiration)
            guard let alerts = try? sources.alerts() else { return }
            wanted = alerts
        }
        let plan = ReminderPlan(wanted: wanted, pending: existing, capacity: capacity)
        if !plan.remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: plan.remove) }
        for alert in plan.add {
            if pending { return }
            if let date = alert.fireDate, date <= Date() { continue }
            try? await center.add(request(for: alert, calendar: calendar))
        }
    }

    private static func loadExpiration() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return SignatureReminder.expiration(in: data)
    }

    static func signatureState(_ date: Date, calendar: Calendar) -> String {
        "Hết hạn \(LedgerFormat.dayMonth(date, calendar: calendar)) lúc \(LedgerFormat.time(date, calendar: calendar))"
    }

    private func request(for alert: ReminderAlert, calendar: Calendar) throws -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.userInfo = ["route": try JSONEncoder().encode(alert.route), "subject": alert.subject]
        content.categoryIdentifier = alert.actionSet ?? ""
        let trigger = alert.fireDate.map { date in
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            // Profile expiration is absolute. Credit reminders follow local wall time.
            if alert.route == .signature { components.timeZone = calendar.timeZone }
            return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        }
        return UNNotificationRequest(identifier: alert.identifier, content: content, trigger: trigger)
    }
}

private extension UNNotificationRequest {
    var reminderRoute: ReminderRoute? {
        if identifier.hasPrefix("CashManagement.credit."), let key = content.userInfo["credit"] as? String {
            return .credit(key)
        }
        guard identifier.hasPrefix(ReminderAlert.prefix), let data = content.userInfo["route"] as? Data else { return nil }
        return try? JSONDecoder().decode(ReminderRoute.self, from: data)
    }

    var pendingReminder: ReminderPlan.Pending {
        guard identifier.hasPrefix(ReminderAlert.prefix), let route = reminderRoute,
              let subject = content.userInfo["subject"] as? String else {
            return .init(identifier: identifier, alert: nil)
        }
        let fireDate = (trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
        let alert = ReminderAlert(key: String(identifier.dropFirst(ReminderAlert.prefix.count)),
                                  subject: subject, fireDate: fireDate,
                                  title: content.title, body: content.body, route: route,
                                  actionSet: content.categoryIdentifier.isEmpty ? nil : content.categoryIdentifier)
        return .init(identifier: identifier, alert: alert)
    }
}

@MainActor
private struct ReminderSources {
    let now: Date
    let calendar: Calendar
    let expiration: Date?

    func alerts() throws -> [ReminderAlert] {
        let sources = [
            try credits(),
            signature()
        ]
        return sources.flatMap { $0 }
    }

    private func signature() -> [ReminderAlert] {
        guard let expiration else { return [] }
        let state = Reminders.signatureState(expiration, calendar: calendar)
        return SignatureReminder.schedule(expiration: expiration, now: now).map { reminder in
            ReminderAlert(key: "signature.\(reminder.hoursBefore)", subject: "signature", fireDate: reminder.fireDate,
                          title: "Chữ ký ứng dụng sắp hết hạn",
                          body: "\(state). Cài lại bằng Sideloadly để dùng tiếp. Dữ liệu vẫn còn trên iPhone.",
                          route: .signature)
        }
    }

    private func credits() throws -> [ReminderAlert] {
        let credits = try NoticeStore.container().mainContext.fetch(FetchDescriptor<StoredCredit>())
        var alerts: [ReminderAlert] = []
        for credit in credits where credit.remindersOn {
            // Include skipped and coincident due dates even with only one offset selected.
            let reminders = Credit.reminders(status: credit.status(now: now), terms: credit.terms,
                                             daysBefore: Set(credit.reminderDays), hour: credit.hour,
                                             minute: credit.minute, cycles: 72, now: now, calendar: calendar)
            alerts += reminders.prefix(ReminderPlan.limit).map { alert(for: credit, reminder: $0) }
        }
        return alerts
    }

    private func alert(for credit: StoredCredit, reminder: CreditReminder) -> ReminderAlert {
        let lent = credit.kind == .lent
        let action = lent ? "hẹn trả" : "đến hạn"
        let suffix: String
        switch reminder.daysLeft {
        case -1: suffix = lent ? "quá hẹn trả" : "quá hạn trả"
        case 0: suffix = "\(action) hôm nay"
        case 1: suffix = "\(action) ngày mai"
        default: suffix = "\(action) sau \(reminder.daysLeft) ngày"
        }
        let due = LedgerFormat.dayMonth(reminder.due, calendar: calendar)
        let subject = "credit.\(credit.reminderID)"
        return ReminderAlert(key: "\(subject).\(Int64(reminder.fireDate.timeIntervalSince1970))",
                             subject: subject, fireDate: reminder.fireDate, title: "\(credit.name) \(suffix)",
                             body: "Hạn trả \(due). Mở Sổ giao dịch để xem số cần trả.",
                             route: .credit(credit.reminderID))
    }
}
