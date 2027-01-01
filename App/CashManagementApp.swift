import CashCore
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

@main
struct CashManagementApp: App {
    init() {
        UNUserNotificationCenter.current().delegate = ReminderDelegate.shared
        AppFont.applyNavigationTitle()
        Appearance.shared.apply()
    }

    var body: some Scene {
        WindowGroup {
            StoreRoot()
                .onOpenURL { QuickEntryRouter.shared.handle($0) }
                .font(AppFont.body)
                .tint(LedgerColors.accent)
                .environment(\.locale, LedgerFormat.locale)
        }
    }
}

private struct StoreRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var lock = AppLock.shared
    @State private var container: ModelContainer?
    @State private var errorMessage: String?
    @State private var sceneID: ObjectIdentifier?
    @State private var restoreFailed = false

    private var needsCover: Bool {
        (lock.isLocked || lock.isCovered) && (sceneID == nil || sceneID != lock.coveredScene)
    }

    var body: some View {
        Group {
            if !lock.wasUnlocked || (sceneID != nil && needsCover) {
                CoverView()
            } else if BackupStore.shared.restorePending {
                RestorePendingView()
            } else if let container {
                RootTabView()
                    .applyDemoScreenPresentation()
                    .modelContainer(container)
                    .disabled(BackupStore.shared.restoreState.blocksWrites)
                    .task(id: lock.mayAnnounce) {
                        if lock.mayAnnounce {
                            await Reminders.shared.requestPermissionIfNeeded(onStart: true)
                        }
                    }
                    .task(id: scenePhase == .active && DeviceSync.shared.isOn) {
                        guard scenePhase == .active, DeviceSync.shared.isOn, !BackupEnvironment.demo else { return }
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .seconds(60)) } catch { return }
                            await SheetSync.shared.poll()
                        }
                    }
                    .task(id: scenePhase) {
                        if scenePhase == .active {
                            await AfterSave.opened(in: container.mainContext)
                        }
                    }
                    .task(id: scenePhase == .active && !lock.isLocked) {
                        guard scenePhase == .active, !lock.isLocked, !BackupEnvironment.demo else { return }
                        while !Task.isCancelled {
                            await PriceStore.shared.refresh(force: false)
                            do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        }
                    }
            } else if let errorMessage {
                ContentUnavailableView {
                    Label {
                        Text("Không mở được dữ liệu")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(LedgerColors.attention)
                    }
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(action: open) {
                        Text("Thử lại")
                            .foregroundStyle(LedgerColors.onAccent)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LedgerColors.canvas.ignoresSafeArea())
            } else {
                ProgressView("Đang mở dữ liệu…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LedgerColors.canvas.ignoresSafeArea())
            }
        }
        .background(SceneReader { id in
            sceneID = id
            Appearance.shared.apply()
            lock.updateCover()
        })
        .overlay {
            if sceneID == nil && needsCover {
                CoverView()
            } else if BackupStore.shared.restoreState == .preparing {
                ProgressView("Đang khôi phục dữ liệu…")
            }
        }
        .accessibilityHidden(needsCover)
        .alert("Khôi phục chưa hoàn tất", isPresented: $restoreFailed) {
            Button("Đóng") { UserDefaults.standard.removeObject(forKey: RestoreFiles.failedKey) }
        } message: {
            Text("Ứng dụng đã mở dữ liệu cũ. Hãy thử khôi phục lại.")
        }
        .onChange(of: lock.isLocked) { _, locked in
            if !locked { showRestoreFailureIfNeeded() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                Appearance.shared.apply()
            }
            lock.sceneChanged(to: phase)
        }
        .task { open() }
    }

    private func showRestoreFailureIfNeeded() {
        guard container != nil, !lock.isLocked, !BackupEnvironment.demo else { return }
        restoreFailed = UserDefaults.standard.bool(forKey: RestoreFiles.failedKey)
    }

    @MainActor
    private func open() {
        do {
            container = try NoticeStore.container()
            showRestoreFailureIfNeeded()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// Track this root's actual scene without removing the view hierarchy or its drafts.
private struct SceneReader: UIViewRepresentable {
    let changed: (ObjectIdentifier?) -> Void

    func makeUIView(context: Context) -> Reader {
        let view = Reader()
        view.changed = changed
        return view
    }

    func updateUIView(_ uiView: Reader, context: Context) {}

    final class Reader: UIView {
        var changed: ((ObjectIdentifier?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window {
                Appearance.shared.apply(to: window)
                if let scene = window.windowScene {
                    Appearance.shared.apply(to: scene)
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.changed?(self?.window?.windowScene.map { ObjectIdentifier($0) })
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func applyDemoScreenPresentation() -> some View {
        #if DEBUG
        modifier(DemoScreenPresenter())
        #else
        self
        #endif
    }
}

#if DEBUG
private struct DemoScreenPresenter: ViewModifier {
    @Environment(\.modelContext) private var context
    @State private var showDemoSettings = false
    @State private var showDemoRecurringForm = false
    @State private var demoCategorySuggestion: CategorySuggestion?
    @State private var didApply = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if DemoScreen.current == .widget {
                    ZStack {
                        Color(uiColor: .systemGray4).ignoresSafeArea()
                        VStack(spacing: 32) {
                            sample(width: 364, height: 170)
                            sample(width: 329, height: 155)
                        }
                    }
                }
            }
            .sheet(isPresented: $showDemoSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showDemoRecurringForm) {
                RecurringFormSheet()
            }
            .sheet(item: $demoCategorySuggestion) { suggestion in
                CategorySuggestionSheet(suggestion: suggestion)
            }
            .onAppear {
                applyIfNeeded()
            }
    }

    private func sample(width: CGFloat, height: CGFloat) -> some View {
        QuickEntryWidgetView()
            .frame(width: width, height: height)
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22))
    }

    @MainActor
    private func applyIfNeeded() {
        guard !didApply, let screen = DemoScreen.current else { return }
        didApply = true
        switch screen {
        case .recurring, .categoryRules, .syncOff, .syncOn, .syncJoin, .syncAgain, .syncFailed,
              .syncUpdate, .syncDamaged, .syncTakeOver, .syncProgress:
            showDemoSettings = true
        case .recurringForm:
            showDemoRecurringForm = true
        case .categoryRule:
            let query = FetchDescriptor<StoredNotice>(
                sortBy: [SortDescriptor(\.receivedAt, order: .reverse)]
            )
            if let notices = try? context.fetch(query),
               let categorized = notices.first(where: { $0.categoryID != nil }),
               let suggestion = try? CategoryRuleStore.suggestion(for: categorized.persistentModelID, in: context) {
                demoCategorySuggestion = suggestion
            }
        default:
            break
        }
    }
}
#endif
