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
        #endif
    }

    let id = UUID()
    let mode: Mode
    var cardID: PersistentIdentifier? = nil
}

struct SavedEntrySnapshot: Equatable {
    let amount: Int64
    let direction: Direction
    let categoryID: String?
    let content: String
    let date: Date
    let cardID: PersistentIdentifier?
    let creditID: PersistentIdentifier?
    let otherCardID: PersistentIdentifier?
    let transferKind: String?

    init(
        amount: Int64,
        direction: Direction,
        categoryID: String?,
        content: String,
        date: Date,
        cardID: PersistentIdentifier?,
        creditID: PersistentIdentifier? = nil,
        otherCardID: PersistentIdentifier? = nil,
        transferKind: String? = nil
    ) {
        self.amount = amount
        self.direction = direction
        self.categoryID = categoryID
        self.content = content
        self.date = date
        self.cardID = cardID
        self.creditID = creditID
        self.otherCardID = otherCardID
        self.transferKind = transferKind
    }

    init?(record: StoredNotice) {
        guard let amount = record.amount,
              let direction = record.direction.flatMap(Direction.init(rawValue:)) else {
            return nil
        }
        self.amount = amount
        self.direction = direction
        self.categoryID = record.categoryID
        self.content = record.memo ?? ""
        self.date = record.receivedAt
        self.cardID = record.card?.persistentModelID
        self.creditID = record.credit?.persistentModelID
        self.otherCardID = record.otherCard?.persistentModelID
        self.transferKind = record.transferKind
    }

    func matches(_ record: StoredNotice) -> Bool {
        guard let current = SavedEntrySnapshot(record: record) else { return false }
        return current == self
    }
}

struct SavedEntryToast: Identifiable, Equatable {
    enum Content: Equatable {
        case entry(amount: Int64, direction: Direction, categoryName: String?)
        case creditMove(title: String, amount: Int64)
    }

    let id: UUID
    let noticeID: PersistentIdentifier
    let snapshot: SavedEntrySnapshot
    let content: Content
    let autoDismiss: Bool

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
        present(QuickEntryTarget(mode: .new, cardID: cardID))
    }

    func openReview(_ snapshot: NoticeSnapshot) {
        present(QuickEntryTarget(mode: .review(snapshot)))
    }

    func notifyNewEntrySaved(
        noticeID: PersistentIdentifier,
        snapshot: SavedEntrySnapshot,
        categoryName: String?
    ) {
        saveFeedbackCount += 1
        let toast = makeToast(
            noticeID: noticeID,
            snapshot: snapshot,
            categoryName: categoryName,
            autoDismiss: true
        )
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
        guard let record = try? NoticeSnapshotQueries.fetchRecord(id: noticeID, in: context),
              let snapshot = SavedEntrySnapshot(record: record) else {
            return
        }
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
            if let record = try? NoticeSnapshotQueries.fetchRecord(id: pending.noticeID, in: context),
               pending.snapshot.matches(record) {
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
        if let pending = pendingToast {
            do {
                if let record = try NoticeSnapshotQueries.fetchRecord(id: pending.noticeID, in: context),
                   pending.snapshot.matches(record) {
                    // Pending toast is still valid.
                } else {
                    pendingToast = nil
                }
            } catch {
                pendingToast = nil
            }
        }

        guard let toast = savedToast else { return }
        do {
            guard let record = try NoticeSnapshotQueries.fetchRecord(id: toast.noticeID, in: context),
                  toast.snapshot.matches(record) else {
                dismissSavedToast()
                return
            }
        } catch {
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
            guard let record = try NoticeSnapshotQueries.fetchRecord(id: toast.noticeID, in: context),
                  toast.snapshot.matches(record) else {
                return
            }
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

    func showDemoSavedToast(
        noticeID: PersistentIdentifier,
        snapshot: SavedEntrySnapshot,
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
        snapshot: SavedEntrySnapshot,
        categoryName: String?,
        autoDismiss: Bool
    ) -> SavedEntryToast {
        SavedEntryToast(
            id: UUID(),
            noticeID: noticeID,
            snapshot: snapshot,
            content: .entry(
                amount: snapshot.amount,
                direction: snapshot.direction,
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
