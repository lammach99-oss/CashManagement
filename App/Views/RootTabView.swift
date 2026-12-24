import SwiftUI

enum AppTab: Hashable {
    case wallet
    case transactions
    case report
}

struct RootTabView: View {
    @State private var selectedTab: AppTab = Self.initialTab()
    @State private var quickEntryRouter = QuickEntryRouter.shared

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Tài sản", systemImage: "wallet.bifold", value: AppTab.wallet) {
                WalletView()
            }

            Tab("Giao dịch", systemImage: "arrow.up.arrow.down", value: AppTab.transactions) {
                TransactionsView()
            }

            Tab("Báo cáo", systemImage: "chart.bar.fill", value: AppTab.report) {
                ReportView()
            }
        }
        .sheet(item: $quickEntryRouter.target) { target in
            QuickEntrySheet(target: target)
        }
        .onAppear {
            quickEntryRouter.markViewReady()
        }
    }

    private static func initialTab() -> AppTab {
        #if DEBUG
        guard let screen = DemoScreen.current else { return .wallet }
        switch screen {
        case .wallet, .entry, .walletEmpty, .manyAssets,
             .goldEntry, .coinEntry, .goldHistory, .goldRing,
             .goldTrades, .goldTradeForm:
            return .wallet
        case .report, .reportQuarter, .reportYear, .reportCategory,
             .sheetOff, .sheetOn:
            return .report
        default:
            return .transactions
        }
        #else
        return .wallet
        #endif
    }
}
