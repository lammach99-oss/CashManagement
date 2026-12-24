import SwiftData
import SwiftUI

@main
struct CashManagementApp: App {
    var body: some Scene {
        WindowGroup {
            StoreRoot()
                .environment(\.locale, Locale(identifier: "vi_VN"))
        }
    }
}

private struct StoreRoot: View {
    @State private var container: ModelContainer?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let container {
                NoticeList().modelContainer(container)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Không mở được dữ liệu", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Thử lại", action: open)
                }
            } else {
                ProgressView("Đang mở dữ liệu…")
            }
        }
        .task { open() }
    }

    @MainActor private func open() {
        do {
            container = try NoticeStore.container()
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
