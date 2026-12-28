import CashCore
import Foundation
import Observation
import SwiftData
import UIKit
import UserNotifications

private enum RecurringAction {
    static let category = "CashManagement.recurring"
    static let record = "CashManagement.recurring.record"
    static let skip = "CashManagement.recurring.skip"

    static func register() {
        let save = UNNotificationAction(identifier: record, title: "Ghi", options: [.authenticationRequired, .foreground])
        let ignore = UNNotificationAction(identifier: skip, title: "Bỏ qua tháng này", options: [.authenticationRequired])
        let actions = UNNotificationCategory(identifier: category, actions: [save, ignore],
                                             intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([actions])
    }
}

// UNUserNotificationCenter holds its delegate weakly. Install this before the first scene opens.
final class ReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderDelegate()

    private override init() {
        super.init()
        RecurringAction.register()
    }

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
            await Reminders.shared.handle(route, action: action)
        }
    }
}

@MainActor @Observable
final class Reminders {
    static let shared = Reminders()
    private(set) var isDenied = false
    private(set) var signatureExpiration: Date?
    var openedCredit: PersistentIdentifier?
    var openedReportMonth: Date?
    var openedBudgets = false
    var openedRecurring: [RecurringID] = []

    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var unacknowledged: [BudgetSnapshot] = []
    @ObservationIgnored private var requesting = false
    @ObservationIgnored private var checkedStart = false
    private let center = UNUserNotificationCenter.current()

    private init() {
        if BackupEnvironment.demo {
            signatureExpiration = Date().addingTimeInterval(5 * 86_400)
        }
    }

    // Nested editors (e.g. inside BudgetsView) own their own sheet bindings.
    func waitForSheets() async throws {
        while UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).contains(where: { scene in
            scene.windows.contains {
                !$0.isHidden && $0.windowLevel == .normal && $0.rootViewController?.presentedViewController != nil
            }
        }) {
            try await Task.sleep(for: .milliseconds(250))
        }
        try Task.checkCancellation()
    }

    // Release the notification callback immediately while editors finish.
    private func afterSheets(_ open: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            do { try await self.waitForSheets() } catch { return }
            open()
        }
    }

    fileprivate func handle(_ route: ReminderRoute, action: String) async {
        switch route {
        case .recurring(let key, let day):
            let id = RecurringID(key: key, dayKey: day)
            if action == UNNotificationDefaultActionIdentifier {
                afterSheets { self.openedRecurring.append(id) }
                return
            }
            guard let context = try? NoticeStore.container().mainContext,
                  let due = try? RecurringStore.occurrence(id, in: context) else { return }
            switch action {
            case RecurringAction.skip:
                try? RecurringStore.skip(id, in: context)
            case RecurringAction.record:
                // EntryStore rejects unconfirmed warnings before saving anything.
                guard due.entry.amount != nil,
                      (try? RecurringStore.record(id, entry: due.entry, in: context)) != nil else {
                    afterSheets { self.openedRecurring.append(id) }
                    return
                }
            default: return
            }
            await refresh()
        case .report(let month):
            guard action == UNNotificationDefaultActionIdentifier else { return }
            afterSheets { self.openedReportMonth = Credit.date(forDay: month, calendar: LedgerFormat.calendar) }
        case .budgets:
            guard action == UNNotificationDefaultActionIdentifier else { return }
            afterSheets { self.openedBudgets = true }
        case .credit(let key):
            guard action == UNNotificationDefaultActionIdentifier else { return }
            afterSheets {
                let query = FetchDescriptor<StoredCredit>(predicate: #Predicate { $0.reminderID == key })
                if let credit = try? NoticeStore.container().mainContext.fetch(query).first {
                    self.openedCredit = credit.persistentModelID
                }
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
            guard let context = try? NoticeStore.container().mainContext,
                  let credits = try? context.fetch(FetchDescriptor<StoredCredit>()),
                  credits.contains(where: { $0.remindersOn && $0.schedule != .none }) ||
                  ((try? context.fetchCount(FetchDescriptor<StoredRecurring>())) ?? 0) > 0 ||
                  ((try? context.fetchCount(FetchDescriptor<StoredBudget>())) ?? 0) > 0 ||
                  (try? MonthlySummary.isEnabled(in: context)) == true else { return }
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

    private func acknowledge(_ warning: BudgetSnapshot) -> Bool {
        do {
            try BudgetStore.markSent(warning, in: NoticeStore.container().mainContext)
            return true
        } catch {
            return false
        }
    }

    private func replaceRequests() async {
        signatureExpiration = Self.loadExpiration()
        let settings = await center.notificationSettings()
        isDenied = settings.authorizationStatus == .denied
        let requests = await center.pendingNotificationRequests()
        // An immediate alert may still be in transit when a second refresh starts.
        let existing = requests.filter { $0.trigger != nil }.map(\.pendingReminder)
        let inTransit = requests.filter { $0.trigger == nil && !$0.pendingReminder.owned }
        let capacity = 64 - inTransit.count - existing.filter { !$0.owned }.count
        unacknowledged = unacknowledged.filter { !acknowledge($0) }
        let calendar = LedgerFormat.calendar
        var wanted: [ReminderAlert] = []
        var warnings: [String: BudgetSnapshot] = [:]
        if !isDenied && settings.authorizationStatus != .notDetermined {
            let sources = ReminderSources(now: Date(), calendar: calendar, expiration: signatureExpiration)
            guard let alerts = try? sources.alerts(warnings: &warnings) else { return }
            wanted = alerts.filter { alert in
                guard let warning = warnings[alert.identifier] else { return true }
                return !unacknowledged.contains {
                    $0.id == warning.id && $0.monthKey == warning.monthKey && $0.state.limit == warning.state.limit &&
                    ($0.state.level == .over || $0.state.level == warning.state.level)
                }
            }
        }
        let plan = ReminderPlan(wanted: wanted, pending: existing, capacity: capacity)
        if !plan.remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: plan.remove) }
        // If foreign requests left less headroom, refill any slots borrowed for immediate delivery.
        var refill = false
        defer { if refill { pending = true } }
        for alert in plan.add {
            if pending { return }
            if let date = alert.fireDate, date <= Date() { continue }
            do {
                try await center.add(request(for: alert, calendar: calendar))
                if let warning = warnings[alert.identifier] {
                    if !acknowledge(warning) { unacknowledged.append(warning) }
                    if capacity < ReminderPlan.limit + warnings.count { refill = true }
                }
            } catch { continue }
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

    func alerts(warnings: inout [String: BudgetSnapshot]) throws -> [ReminderAlert] {
        let context = try NoticeStore.container().mainContext
        var alerts = try credits()
        alerts += signature()
        if try MonthlySummary.isEnabled(in: context) { alerts += summaries() }
        for row in try context.fetch(FetchDescriptor<StoredRecurring>()) {
            let schedule = row.schedule(now: now, cycles: ReminderPlan.limit, calendar: calendar)
            alerts += schedule.reminders.prefix(ReminderPlan.limit).map { recurring(row, reminder: $0) }
        }
        for warning in try BudgetStore.warnings(now: now, in: context) {
            let subject = "budget." + (warning.category?.id ?? "total")
            let name = notificationName(warning.name, fallback: "Danh mục chi")
            let title = warning.state.level == .over ? "Vượt ngân sách" : "Sắp hết ngân sách"
            let alert = ReminderAlert(key: subject, subject: subject, fireDate: nil, title: title,
                                      body: "\(name) đã dùng \(warning.state.percent)% ngân sách.", route: .budgets)
            warnings[alert.identifier] = warning
            alerts.append(alert)
        }
        return alerts
    }

    // Free text may contain a typed amount even when the amount field is omitted.
    private func notificationName(_ text: String, fallback: String) -> String {
        text.isEmpty || text.contains(where: \.isNumber) ? fallback : text
    }

    private func summaries() -> [ReminderAlert] {
        (0...ReminderPlan.limit).compactMap { offset in
            let first = calendar.monthlyDate(day: 1, in: now, monthOffset: offset)
            guard let fire = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: first), fire > now
            else { return nil }
            let month = Report.shift(first, by: -1, period: .month, calendar: calendar)
            let key = Credit.dayKey(month, calendar: calendar)
            return ReminderAlert(key: "summary.\(key)", subject: "summary", fireDate: fire,
                                 title: "Báo cáo tháng đã sẵn sàng",
                                 body: "Mở Sổ giao dịch để xem thu chi tháng vừa qua.", route: .report(month: key))
        }
    }

    private func recurring(_ row: StoredRecurring, reminder: CreditReminder) -> ReminderAlert {
        let subject = "recurring.\(row.key)"
        let id = RecurringID(key: row.key, dayKey: Credit.dayKey(reminder.due, calendar: calendar))
        let due = LedgerFormat.dayMonth(reminder.due, calendar: calendar)
        let title = notificationName(row.content, fallback: "Giao dịch định kỳ")
        return ReminderAlert(key: "\(subject).\(id.dayKey).\(reminder.daysLeft)", subject: subject,
                             fireDate: reminder.fireDate, title: title, body: "Kỳ ngày \(due) đang chờ ghi.",
                             route: .recurring(id.key, day: id.dayKey), actionSet: RecurringAction.category)
    }

    private func signature() -> [ReminderAlert] {
        guard let expiration else { return [] }
        let state = Reminders.signatureState(expiration, calendar: calendar)
        return SignatureReminder.schedule(expiration: expiration, now: now).map { reminder in
            ReminderAlert(key: "signature.\(reminder.hoursBefore)", subject: "signature", fireDate: reminder.fireDate,
                          title: "Chữ ký ứng dụng sắp hết hạn",
                          body: "\(state). Cài lại bằng Sideloadly để dùng tiếp. Dữ liệu vẫn còn trên máy.",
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
        let name = notificationName(credit.name, fallback: CreditFormat.kindShortTitle(credit.kind))
        let body = lent ? "Hẹn trả \(due). Mở Sổ giao dịch để xem số cần thu."
            : "Hạn trả \(due). Mở Sổ giao dịch để xem số cần trả."
        return ReminderAlert(key: "\(subject).\(Int64(reminder.fireDate.timeIntervalSince1970))",
                             subject: subject, fireDate: reminder.fireDate, title: "\(name) \(suffix)",
                             body: body, route: .credit(credit.reminderID))
    }
}
