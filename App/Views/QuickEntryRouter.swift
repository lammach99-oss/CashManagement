import CashCore
import Foundation
import Observation
import SwiftData
import UIKit

struct QuickEntryTarget: Identifiable {
    enum Mode {
        case new
        case edit(PersistentIdentifier)
        case review(NoticeSnapshot)
        #if DEBUG
        case demoNew
        case demoCalc
        case demoMove
        #endif
    }

    let id = UUID()
    let mode: Mode
    var cardID: PersistentIdentifier? = nil
    var capture: ScreenCapture?
    var link: QuickEntryLink?
}

extension LedgerRow where ID == PersistentIdentifier {
    // If the post-save fetch failed, the sheet has only the typed fields. Undo still
    // requires a complete match when the router fetches the saved record again.
    init(id: PersistentIdentifier, amount: Int64, direction: Direction, categoryID: String?,
         content: String, date: Date, cardID: PersistentIdentifier?, creditID: PersistentIdentifier?) {
        self.init(id: id, receivedAt: date, sourceName: "Nhập tay")
        isManual = true
        processed = true
        self.amount = amount
        self.direction = direction
        self.categoryID = categoryID
        memo = content
        self.cardID = cardID
        self.creditID = creditID
    }
}

struct SavedEntryToast: Identifiable, Equatable {
    enum Content: Equatable {
        case entry(amount: Int64, direction: Direction, categoryName: String?)
        case creditMove(title: String, amount: Int64)
    }

    let id: UUID
    let noticeID: PersistentIdentifier
    let snapshot: NoticeSnapshot
    let content: Content
    let autoDismiss: Bool

    @MainActor
    func unchangedRecord(in context: ModelContext) throws -> StoredNotice? {
        guard let record = try NoticeSnapshotQueries.fetchRecord(id: noticeID, in: context),
              snapshot.isSameEntry(as: NoticeSnapshot(record)) else { return nil }
        return record
    }

    var displayMessage: String {
        switch content {
        case .entry(let amount, let direction, let categoryName):
            let signed = LedgerFormat.signedAmount(amount, direction: direction)
            if let categoryName, !categoryName.isEmpty {
                return "Đã ghi \(signed), \(categoryName)"
            }
            return "Đã ghi \(signed)"
        case .creditMove(let title, let amount):
            return "Đã ghi \(title), \(LedgerFormat.displayAmount(amount))"
        }
    }
}

@MainActor
@Observable
final class QuickEntryRouter {
    static let shared = QuickEntryRouter()

    private static let autoDismissDuration: TimeInterval = 5

    var target: QuickEntryTarget?
    // One waiting form, so a plain request can never inherit an earlier widget choice.
    private var pendingForm: QuickEntryTarget?
    private var pendingCapture: ScreenCapture?
    var hasPendingShortcut: Bool { pendingForm != nil || pendingCapture != nil }

    func requestForm(link: QuickEntryLink? = nil) {
        if case .new = target?.mode { return }
        pendingForm = QuickEntryTarget(mode: .new, link: link)
    }

    func handle(_ url: URL) {
        guard let link = QuickEntryLink(url: url), (try? BackupStore.shared.captureBlocked) == false else { return }
        requestForm(link: link)
    }

    func queue(_ capture: ScreenCapture) throws {
        try ScreenCapture.requireAvailable()
        guard pendingCapture == nil else { throw ScreenCaptureError.pending }
        pendingCapture = capture
    }

    func openPendingShortcut() {
        guard target == nil, hasPendingShortcut else { return }
        if let capture = pendingCapture {
            pendingCapture = nil
            do {
                try ScreenCapture.requireAvailable()
                present(QuickEntryTarget(mode: .new, capture: capture))
            } catch {
                pendingForm = nil
                undoErrorMessage = error.localizedDescription
            }
        } else if let form = pendingForm {
            pendingForm = nil
            do {
                try ScreenCapture.requireAvailable()
                present(form)
            } catch {
                undoErrorMessage = error.localizedDescription
            }
        }
    }

    var savedToast: SavedEntryToast?
    var saveFeedbackCount = 0
    var undoErrorMessage: String?

    // Shortcuts can ask for the form before the tabs exist on a cold launch.
    @ObservationIgnored private var isViewReady = false
    @ObservationIgnored private var pendingTarget: QuickEntryTarget?
    @ObservationIgnored private var pendingToast: SavedEntryToast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var announcementTask: Task<Void, Never>?
    @ObservationIgnored private var dismissDeadline: Date?
    @ObservationIgnored private var remainingAutoDismiss: TimeInterval?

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

    func openNew(cardID: PersistentIdentifier? = nil) {
        if case .new = target?.mode { return }
        pendingForm = nil
        present(QuickEntryTarget(mode: .new, cardID: cardID))
    }

    func openReview(_ snapshot: NoticeSnapshot) {
        present(QuickEntryTarget(mode: .review(snapshot)))
    }

    func notifyNewEntrySaved(
        noticeID: PersistentIdentifier,
        snapshot: NoticeSnapshot,
        categoryName: String?
    ) {
        saveFeedbackCount += 1
        guard let toast = makeToast(
            noticeID: noticeID,
            snapshot: snapshot,
            categoryName: categoryName,
            autoDismiss: true
        ) else { return }
        cancelTimers()
        remainingAutoDismiss = nil

        if target != nil {
            savedToast = nil
            pendingToast = toast
        } else {
            pendingToast = nil
            activateToast(toast)
        }
    }

    func notifyCreditMoveSaved(
        noticeID: PersistentIdentifier,
        title: String,
        amount: Int64,
        in context: ModelContext
    ) {
        saveFeedbackCount += 1
        guard let record = try? NoticeSnapshotQueries.fetchRecord(id: noticeID, in: context) else { return }
        let snapshot = NoticeSnapshot(record)
        guard snapshot.isParsed else { return }
        let toast = SavedEntryToast(
            id: UUID(),
            noticeID: noticeID,
            snapshot: snapshot,
            content: .creditMove(title: title, amount: amount),
            autoDismiss: true
        )
        cancelTimers()
        remainingAutoDismiss = nil
        pendingToast = nil
        activateToast(toast)
    }

    func handleEntrySheetDismissed(in context: ModelContext) {
        if let pending = pendingToast {
            pendingToast = nil
            if (try? pending.unchangedRecord(in: context)) != nil {
                activateToast(pending)
            }
            return
        }

        reconcileSavedToast(in: context)
        guard let toast = savedToast,
              toast.autoDismiss,
              !UIAccessibility.isVoiceOverRunning,
              let remaining = remainingAutoDismiss else {
            return
        }
        remainingAutoDismiss = nil
        if remaining <= 0 {
            dismissSavedToast()
        } else {
            scheduleAutoDismiss(for: toast.id, after: remaining)
        }
    }

    func handleVoiceOverStatusChanged() {
        if UIAccessibility.isVoiceOverRunning {
            cancelDismissTimer()
            remainingAutoDismiss = nil
        } else if let toast = savedToast, toast.autoDismiss, target == nil, dismissTask == nil {
            scheduleAutoDismiss(for: toast.id, after: Self.autoDismissDuration)
        }
    }

    func reconcileSavedToast(in context: ModelContext) {
        if let pending = pendingToast, (try? pending.unchangedRecord(in: context)) == nil {
            pendingToast = nil
        }
        if let toast = savedToast, (try? toast.unchangedRecord(in: context)) == nil {
            dismissSavedToast()
        }
    }

    func dismissSavedToast() {
        cancelTimers()
        remainingAutoDismiss = nil
        savedToast = nil
    }

    func undoSavedToast(in context: ModelContext) {
        guard let toast = savedToast else { return }
        dismissSavedToast()
        do {
            guard let record = try toast.unchangedRecord(in: context) else { return }
            try NoticeStore.delete(record, in: context)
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

    func openDemoMove() {
        present(QuickEntryTarget(mode: .demoMove))
    }

    func showDemoSavedToast(
        noticeID: PersistentIdentifier,
        snapshot: NoticeSnapshot,
        categoryName: String?
    ) {
        cancelTimers()
        remainingAutoDismiss = nil
        pendingToast = nil
        savedToast = makeToast(
            noticeID: noticeID,
            snapshot: snapshot,
            categoryName: categoryName,
            autoDismiss: false
        )
    }
    #endif

    private func makeToast(
        noticeID: PersistentIdentifier,
        snapshot: NoticeSnapshot,
        categoryName: String?,
        autoDismiss: Bool
    ) -> SavedEntryToast? {
        guard let amount = snapshot.amount, let direction = snapshot.direction else { return nil }
        return SavedEntryToast(
            id: UUID(),
            noticeID: noticeID,
            snapshot: snapshot,
            content: .entry(
                amount: amount,
                direction: direction,
                categoryName: categoryName
            ),
            autoDismiss: autoDismiss
        )
    }

    private func activateToast(_ toast: SavedEntryToast) {
        cancelTimers()
        remainingAutoDismiss = nil
        savedToast = toast

        if UIAccessibility.isVoiceOverRunning {
            let toastID = toast.id
            announcementTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled,
                      self.savedToast?.id == toastID,
                      UIAccessibility.isVoiceOverRunning, AppLock.shared.mayAnnounce else {
                    return
                }
                // Built after the wait, so amounts hidden meanwhile are not spoken.
                let announcement = "\(LedgerFormat.spoken(toast.displayMessage)). Có thể hoàn tác."
                UIAccessibility.post(notification: .announcement, argument: announcement)
            }
            return
        }

        guard toast.autoDismiss else { return }
        scheduleAutoDismiss(for: toast.id, after: Self.autoDismissDuration)
    }

    private func scheduleAutoDismiss(for toastID: UUID, after duration: TimeInterval) {
        cancelDismissTimer()
        dismissDeadline = Date().addingTimeInterval(duration)
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            if self.savedToast?.id == toastID {
                self.savedToast = nil
                self.dismissTask = nil
                self.dismissDeadline = nil
                self.remainingAutoDismiss = nil
            }
        }
    }

    private func cancelDismissTimer() {
        dismissTask?.cancel()
        dismissTask = nil
        dismissDeadline = nil
    }

    private func cancelTimers() {
        cancelDismissTimer()
        announcementTask?.cancel()
        announcementTask = nil
    }

    private func present(_ newTarget: QuickEntryTarget) {
        if let deadline = dismissDeadline {
            remainingAutoDismiss = max(0, deadline.timeIntervalSinceNow)
            cancelDismissTimer()
        }
        if isViewReady {
            target = newTarget
        } else {
            pendingTarget = newTarget
        }
    }
}
