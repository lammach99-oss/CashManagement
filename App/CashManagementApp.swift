import SwiftData
import SwiftUI

@main
struct CashManagementApp: App {
    var body: some Scene {
        WindowGroup {
            StoreRoot()
                .tint(LedgerColors.accent)
                .environment(\.locale, LedgerFormat.locale)
        }
    }
}

private struct StoreRoot: View {
    @State private var container: ModelContainer?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let container {
                TransactionsView()
                    .modelContainer(container)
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
            } else {
                ProgressView("Đang mở dữ liệu…")
            }
        }
        .task { open() }
    }

    @MainActor
    private func open() {
        do {
            container = try NoticeStore.container()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
