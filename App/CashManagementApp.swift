import SwiftData
import SwiftUI

@main
struct CashManagementApp: App {
    init() {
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
    @State private var container: ModelContainer?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let container {
                RootTabView()
                    .task {
                        // Allow the root's notification subscription to attach on cold launch.
                        await Task.yield()
                        QuickEntryRoute.rootAppeared()
                    }
                    .onDisappear { QuickEntryRoute.rootDisappeared() }
                    .modelContainer(container)
                    .task(id: scenePhase) {
                        if scenePhase == .active { await PriceStore.shared.refresh(force: false) }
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
