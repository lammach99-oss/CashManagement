import CashCore
import Foundation
import Observation
import SwiftData
import UserNotifications

private let reminderPrefix = "CashManagement.credit."

// UNUserNotificationCenter holds its delegate weakly. Install this before the first scene opens.
final class CreditNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = CreditNotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              request.identifier.hasPrefix(reminderPrefix), let key = request.content.userInfo["credit"] as? String
        else { completionHandler(); return }
        Task { @MainActor in
            defer { completionHandler() }
            let query = FetchDescriptor<StoredCredit>(predicate: #Predicate { $0.reminderID == key })
            if let credit = try? NoticeStore.container().mainContext.fetch(query).first {
                CreditReminders.shared.openedCredit = credit.persistentModelID
            }
        }
    }
}

@MainActor @Observable
final class CreditReminders {
    static let shared = CreditReminders()
    private(set) var isDenied = false
    var openedCredit: PersistentIdentifier?

    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var requesting = false
    private let center = UNUserNotificationCenter.current()

    private init() {}

    func requestPermissionIfNeeded() async {
        #if DEBUG
        if DemoScreen.current != nil { return }
        #endif
        guard !requesting else { return }
        requesting = true
        defer { requesting = false }
        let settings = await center.notificationSettings()
        isDenied = settings.authorizationStatus == .denied
        guard settings.authorizationStatus == .notDetermined,
              let credits = try? NoticeStore.container().mainContext.fetch(FetchDescriptor<StoredCredit>()),
              credits.contains(where: { $0.remindersOn && $0.schedule != .none }) else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refresh()
    }

    // Serialize replacements. The intent must be able to await even an already running refresh.
    func refresh() async {
        #if DEBUG
        if DemoScreen.current != nil { return }
        #endif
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
        let settings = await center.notificationSettings()
        isDenied = settings.authorizationStatus == .denied
        let requests = await center.pendingNotificationRequests()
        let owned = requests.filter { $0.identifier.hasPrefix(reminderPrefix) }
        let capacity = min(60, max(0, 64 - (requests.count - owned.count)))
        var upcoming: [(credit: StoredCredit, reminder: CreditReminder)] = []
        let calendar = LedgerFormat.calendar
        let now = Date()
        if !isDenied && settings.authorizationStatus != .notDetermined {
            guard let credits = try? NoticeStore.container().mainContext.fetch(FetchDescriptor<StoredCredit>()) else { return }
            for credit in credits where credit.remindersOn {
                // Include skipped and coincident due dates even with only one offset selected.
                let alerts = Credit.reminders(status: credit.status(now: now), terms: credit.terms,
                                              daysBefore: Set(credit.reminderDays), hour: credit.hour,
                                              minute: credit.minute, cycles: 72, now: now, calendar: calendar)
                upcoming += alerts.prefix(capacity).map { (credit, $0) }
            }
        }
        upcoming.sort {
            if $0.reminder.fireDate == $1.reminder.fireDate { return $0.credit.reminderID < $1.credit.reminderID }
            return $0.reminder.fireDate < $1.reminder.fireDate
        }
        let wanted = upcoming.prefix(capacity).map { request(for: $0.credit, reminder: $0.reminder, calendar: calendar) }
        let identifiers = Set(wanted.map(\.identifier))
        let stale = owned.map(\.identifier).filter { !identifiers.contains($0) }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        for request in wanted {
            if pending { return }
            if owned.contains(where: {
                $0.identifier == request.identifier && $0.content.title == request.content.title &&
                $0.content.body == request.content.body
            }) { continue }
            try? await center.add(request)
        }
    }

    private func request(for credit: StoredCredit, reminder: CreditReminder, calendar: Calendar) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        let lent = credit.kind == .lent
        let action = lent ? "hẹn trả" : "đến hạn"
        let suffix: String
        switch reminder.daysLeft {
        case -1: suffix = lent ? "quá hẹn trả" : "quá hạn trả"
        case 0: suffix = "\(action) hôm nay"
        case 1: suffix = "\(action) ngày mai"
        default: suffix = "\(action) sau \(reminder.daysLeft) ngày"
        }
        content.title = "\(credit.name) \(suffix)"
        let due = LedgerFormat.dayMonth(reminder.due, calendar: calendar)
        content.body = "Hạn trả \(due). Mở Sổ giao dịch để xem số cần trả."
        content.sound = .default
        content.userInfo = ["credit": credit.reminderID]
        let date = calendar.dateComponents([.timeZone, .year, .month, .day, .hour, .minute], from: reminder.fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
        let id = reminderPrefix + credit.reminderID + "." + String(Int64(reminder.fireDate.timeIntervalSince1970))
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }
}
