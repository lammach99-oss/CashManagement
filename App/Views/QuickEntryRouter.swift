import CashCore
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
        case demoCalc
        #endif
    }

    let id = UUID()
    let mode: Mode
}

struct SavedEntryToast: Identifiable, Equatable {
    let id: UUID
    let noticeID: PersistentIdentifier
    let message: String
    let autoDismiss: Bool
}

@MainActor
@Observable
final class QuickEntryRouter {
    static let shared = QuickEntryRouter()

    var target: QuickEntryTarget?
    var savedToast: SavedEntryToast?
    var saveFeedbackCount = 0
    var undoErrorMessage: String?

    // Shortcuts can ask for the form before the tabs exist on a cold launch.
    @ObservationIgnored private var isViewReady = false
    @ObservationIgnored private var pendingTarget: QuickEntryTarget?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    private init() {}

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

    func notifyNewEntrySaved(
        noticeID: PersistentIdentifier,
        amount: Int64,
        direction: Direction,
        categoryName: String?
    ) {
        saveFeedbackCount += 1
        showToast(
            noticeID: noticeID,
            amount: amount,
            direction: direction,
            categoryName: categoryName,
            autoDismiss: true
        )
    }

    func dismissSavedToast() {
        dismissTask?.cancel()
        dismissTask = nil
        savedToast = nil
    }

    func undoSavedToast(in context: ModelContext) {
        guard let toast = savedToast else { return }
        dismissSavedToast()
        do {
            if let record = try NoticeSnapshotQueries.fetchRecord(id: toast.noticeID, in: context) {
                try NoticeStore.delete(record, in: context)
            }
        } catch {
            undoErrorMessage = error.localizedDescription
        }
    }

    #if DEBUG
    func openDemoExample() {
        present(QuickEntryTarget(mode: .demoNew))
    }

    func openDemoCalc() {
        present(QuickEntryTarget(mode: .demoCalc))
    }

    func showDemoSavedToast(
        noticeID: PersistentIdentifier,
        amount: Int64,
        direction: Direction,
        categoryName: String?
    ) {
        showToast(
            noticeID: noticeID,
            amount: amount,
            direction: direction,
            categoryName: categoryName,
            autoDismiss: false
        )
    }
    #endif

    private func showToast(
        noticeID: PersistentIdentifier,
        amount: Int64,
        direction: Direction,
        categoryName: String?,
        autoDismiss: Bool
    ) {
        dismissTask?.cancel()
        dismissTask = nil

        let signed = LedgerFormat.signedAmount(amount, direction: direction)
        let message: String
        if let categoryName, !categoryName.isEmpty {
            message = "Đã ghi \(signed) · \(categoryName)"
        } else {
            message = "Đã ghi \(signed)"
        }

        let toast = SavedEntryToast(
            id: UUID(),
            noticeID: noticeID,
            message: message,
            autoDismiss: autoDismiss
        )
        savedToast = toast

        guard autoDismiss else { return }
        let toastID = toast.id
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            if self.savedToast?.id == toastID {
                self.savedToast = nil
                self.dismissTask = nil
            }
        }
    }

    private func present(_ newTarget: QuickEntryTarget) {
        if isViewReady {
            target = newTarget
        } else {
            pendingTarget = newTarget
        }
    }
}
