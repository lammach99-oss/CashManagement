import Combine
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

@MainActor
enum AfterSave {
    @Observable fileprivate final class Signal {
        var revision = 0
    }

    private static let signal = Signal()
    static var revision: Int { signal.revision }

    private static let clock = Publishers.Merge3(
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
    )
    .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
    .sink { _ in signal.revision += 1 }

    // Raw notices, history, seed cards and sync IDs must not start another round of follow-ups.
    static func saveOnly(_ context: ModelContext, staging: Bool = false) throws {
        do {
            if !staging, let error = BackupStore.shared.writeError { throw error }
            let changed = context.hasChanges
            try context.save()
            if changed && !staging { BackupStore.changed() }
        } catch {
            context.rollback()
            throw error
        }
    }

    static func commit(in context: ModelContext, failure: Error? = AssetError.save) throws {
        do { try saveOnly(context) }
        catch { throw failure ?? error }
        pending = followUp(in: context)
    }

    static func opened(in context: ModelContext) async {
        _ = clock
        await followUp(in: context, opening: true).value
    }

    // Commits and the intent's handoff are synchronous on the main actor until this await.
    private static var pending: Task<Void, Never>?

    static func finishCapture() async {
        await pending?.value
        await SheetSync.shared.syncAfterCapture()
    }

    private static func followUp(in context: ModelContext, opening: Bool = false) -> Task<Void, Never> {
        DailyTotal.record(in: context)
        signal.revision += 1
        if opening {
            Task { await SheetSync.shared.sync() }
        } else {
            SheetSync.shared.schedule()
        }
        return Task {
            await Reminders.shared.refresh()
        }
    }
}

@MainActor
private struct LedgerRefresh: ViewModifier {
    let reload: @MainActor () -> Void
    @State private var seen: Int?

    func body(content: Content) -> some View {
        content
            .onAppear { refresh() }
            .onChange(of: AfterSave.revision) { refresh() }
    }

    private func refresh() {
        let revision = AfterSave.revision
        guard seen != revision else { return }
        seen = revision
        reload()
    }
}

extension View {
    @MainActor func onLedgerRefresh(_ reload: @escaping @MainActor () -> Void) -> some View {
        modifier(LedgerRefresh(reload: reload))
    }
}
