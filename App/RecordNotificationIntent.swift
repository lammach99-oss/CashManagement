import AppIntents
import CashCore
import Foundation

enum IntentBank: String, AppEnum {
    case techcombank, momo

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Nguồn thông báo"
    // Keep literal names for AppIntents metadata extraction.
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .techcombank: "Techcombank", .momo: "MoMo"
    ]

    var source: BankSource {
        switch self {
        case .techcombank: return .techcombank
        case .momo: return .momo
        }
    }
}

struct RecordNotificationIntent: AppIntent {
    static let title: LocalizedStringResource = "Ghi thông báo giao dịch"
    static let openAppWhenRun: Bool = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "Nguồn") var source: IntentBank
    @Parameter(title: "Tiêu đề") var notificationTitle: String?
    @Parameter(title: "Phụ đề") var subtitle: String?
    @Parameter(title: "Nội dung") var body: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        // An error, not a dialog: a result with a dialog would show a banner for every bank notice.
        let notice = BankNotice(source: source.source, title: notificationTitle ?? "",
                                subtitle: subtitle ?? "", body: body ?? "", receivedAt: Date())
        guard try NoticeStore.capture(notice) else { return .result() }
        await Reminders.shared.refresh()
        await SheetSync.shared.syncAfterCapture()
        return .result()
    }
}
