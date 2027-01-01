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

    private static let clock: AnyCancellable = Publishers.Merge3(
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
        NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
    )
    .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
    .sink { _ in
        Task { @MainActor in
            guard let context = try? NoticeStore.container().mainContext else { return }
            await opened(in: context)
        }
    }

    static func rawNoticeSaved() {
        signal.revision += 1
        if SheetSync.shared.device.isOn { SheetSync.shared.schedule() }
    }

    #if DEBUG
    static var prices = PriceStore.shared
    #else
    private static let prices = PriceStore.shared
    #endif

    static func merged(in context: ModelContext) {
        BackupStore.changed()
        pending = followUp(in: context, merged: true)
        prices.requestRefresh(force: false)
    }

    // SwiftData saves and rolls back the entire context. Leave another writer's insert alone.
    static func begin(in context: ModelContext, including record: StoredNotice? = nil) throws {
        guard context.insertedModelsArray.allSatisfy({ $0 === record }) else { throw AssetError.save }
    }

    static func attempt<T>(in context: ModelContext, failure: Error? = nil, _ change: () throws -> T) throws -> T {
        do {
            return try change()
        } catch {
            if context.hasChanges { context.rollback() }
            throw failure ?? error
        }
    }

    // Raw notices, history, seed cards and sync IDs must not start another round of follow-ups.
    static func saveOnly(_ context: ModelContext, staging: Bool = false) throws {
        try attempt(in: context) {
            if !staging, let error = BackupStore.shared.writeError { throw error }
            let changed = context.hasChanges
            try context.save()
            if changed && !staging { BackupStore.changed() }
        }
    }

    static func commit(in context: ModelContext, failure: Error? = AssetError.save) throws {
        do { try saveOnly(context) }
        catch { throw failure ?? error }
        pending = followUp(in: context)
    }

    static func opened(in context: ModelContext) async {
        _ = clock
        guard BackupStore.shared.writeError == nil, !context.hasChanges else { return }
        await followUp(in: context, opening: true).value
    }

    // Commits and the intent's handoff are synchronous on the main actor until this await.
    private static var pending: Task<Void, Never>?

    static func finishCapture() async {
        await pending?.value
        await SheetSync.shared.syncAfterCapture()
    }

    private static func followUp(in context: ModelContext, opening: Bool = false, merged: Bool = false) -> Task<Void, Never> {
        DailyTotal.record(in: context)
        signal.revision += 1
        if opening {
            Task { await SheetSync.shared.sync() }
        } else if !merged {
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

@MainActor
private struct SyncHold: ViewModifier {
    let active: Bool
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { SheetSync.shared.setSyncHold(token, active: active) }
            .onChange(of: active) { _, value in SheetSync.shared.setSyncHold(token, active: value) }
            .onDisappear { SheetSync.shared.setSyncHold(token, active: false) }
    }
}

extension View {
    @MainActor func holdsSync(while active: Bool = true) -> some View {
        modifier(SyncHold(active: active))
    }

    @MainActor @ViewBuilder
    func refreshableWithSync() -> some View {
        if DeviceSync.shared.isOn {
            refreshable { await SheetSync.shared.refreshIfActive() }
        } else {
            self
        }
    }

    @MainActor func onLedgerRefresh(_ reload: @escaping @MainActor () -> Void) -> some View {
        modifier(LedgerRefresh(reload: reload))
    }
}
