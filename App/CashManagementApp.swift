import SwiftData
import SwiftUI
import UserNotifications

@main
struct CashManagementApp: App {
    init() {
        UNUserNotificationCenter.current().delegate = CreditNotificationDelegate.shared
        AppFont.applyNavigationTitle()
    }

    var body: some Scene {
        WindowGroup {
            StoreRoot()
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

    var body: some View {
        Group {
            if lock.isLocked {
                Button("Mở khóa sổ giao dịch") { Task { await lock.unlock() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .foregroundStyle(LedgerColors.onAccent)
            } else if BackupStore.shared.restorePending {
                Text("Đã chuẩn bị khôi phục. Hãy đóng hẳn và mở lại ứng dụng.")
                    .multilineTextAlignment(.center)
                    .padding()
            } else if let container {
                RootTabView()
                    .modelContainer(container)
                    .task(id: scenePhase) {
                        if scenePhase == .active {
                            DailyTotal.record(in: container.mainContext)
                            await CreditReminders.shared.refresh()
                            await PriceStore.shared.refresh(force: false)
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
        .onChange(of: scenePhase, initial: true) { _, phase in lock.sceneChanged(to: phase) }
        .task { open() }
    }

    @MainActor
    private func open() {
        do {
            container = try NoticeStore.container()
            _ = SheetSync.shared
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
