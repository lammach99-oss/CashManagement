import Foundation
import Observation
import SwiftData

struct QuickEntryTarget: Identifiable {
    enum Mode {
        case new
        case edit(PersistentIdentifier)
        case review(NoticeSnapshot)
        #if DEBUG
        case demoNew
        #endif
    }

    let id = UUID()
    let mode: Mode
}

@MainActor
@Observable
final class QuickEntryRouter {
    static let shared = QuickEntryRouter()
    static let openNotification = Notification.Name("CashManagement.OpenQuickEntry")

    var target: QuickEntryTarget?

    @ObservationIgnored private var isObserving = false
    @ObservationIgnored private var isViewReady = false
    @ObservationIgnored private var pendingTarget: QuickEntryTarget?
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {}

    func startObserving() {
        guard !isObserving else { return }
        isObserving = true
        observer = NotificationCenter.default.addObserver(
            forName: Self.openNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                QuickEntryRouter.shared.openNew()
            }
        }
    }

    func markViewReady() {
        isViewReady = true
        if let pending = pendingTarget {
            pendingTarget = nil
            Task { @MainActor in
                self.target = pending
            }
        }
    }

    func openNew() {
        if case .new = target?.mode { return }
        present(QuickEntryTarget(mode: .new))
    }

    func openReview(_ snapshot: NoticeSnapshot) {
        present(QuickEntryTarget(mode: .review(snapshot)))
    }

    #if DEBUG
    func openDemoExample() {
        present(QuickEntryTarget(mode: .demoNew))
    }
    #endif

    private func present(_ newTarget: QuickEntryTarget) {
        if isViewReady {
            target = newTarget
        } else {
            pendingTarget = newTarget
        }
    }
}
