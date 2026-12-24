import SwiftUI

enum AppTab: Hashable {
    case wallet
    case transactions
}

struct RootTabView: View {
    @State private var selectedTab: AppTab = Self.initialTab()

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Tài sản", systemImage: "wallet.bifold", value: AppTab.wallet) {
                WalletView()
            }

            Tab("Giao dịch", systemImage: "arrow.up.arrow.down", value: AppTab.transactions) {
                TransactionsView()
            }
        }
    }

    private static func initialTab() -> AppTab {
        #if DEBUG
        guard let screen = DemoScreen.current else { return .wallet }
        switch screen {
        case .wallet, .entry, .walletEmpty, .manyAssets:
            return .wallet
        default:
            return .transactions
        }
        #else
        return .wallet
        #endif
    }
}
