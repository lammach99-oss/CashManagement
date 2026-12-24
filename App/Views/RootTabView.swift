import SwiftData
import SwiftUI

enum AppTab: Hashable {
    case wallet
    case transactions
    case report
}

struct RootTabView: View {
    @State private var selectedTab: AppTab = Self.initialTab()
    @State private var quickEntryRouter = QuickEntryRouter.shared

    private var hasUndoError: Binding<Bool> {
        Binding(
            get: { quickEntryRouter.undoErrorMessage != nil },
            set: { if !$0 { quickEntryRouter.undoErrorMessage = nil } }
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Tài sản", systemImage: "wallet.bifold", value: AppTab.wallet) {
                WalletView()
                    .savedEntryToast(router: quickEntryRouter)
            }

            Tab("Giao dịch", systemImage: "arrow.up.arrow.down", value: AppTab.transactions) {
                TransactionsView()
                    .savedEntryToast(router: quickEntryRouter)
            }

            Tab("Báo cáo", systemImage: "chart.bar.fill", value: AppTab.report) {
                ReportView()
                    .savedEntryToast(router: quickEntryRouter)
            }
        }
        .sheet(item: $quickEntryRouter.target) { target in
            QuickEntrySheet(target: target)
        }
        .alert("Lỗi dữ liệu", isPresented: hasUndoError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(quickEntryRouter.undoErrorMessage ?? "")
        }
        .sensoryFeedback(.success, trigger: quickEntryRouter.saveFeedbackCount)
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

private extension View {
    func savedEntryToast(router: QuickEntryRouter) -> some View {
        modifier(SavedEntryToastOverlay(router: router))
    }
}

private struct SavedEntryToastOverlay: ViewModifier {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let router: QuickEntryRouter

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = router.savedToast {
                    SavedEntryToastBar(message: toast.message) {
                        router.undoSavedToast(in: context)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .transition(toastTransition)
                }
            }
            .animation(toastAnimation, value: router.savedToast)
    }

    private var toastTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: .bottom).combined(with: .opacity)
    }

    private var toastAnimation: Animation {
        if reduceMotion {
            return .easeInOut(duration: 0.16)
        }
        return .spring(duration: 0.3, bounce: 0.15)
    }
}

private struct SavedEntryToastBar: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let message: String
    let onUndo: @MainActor () -> Void

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    messageText
                    undoButton
                }
            } else {
                HStack(spacing: 12) {
                    messageText
                    Spacer(minLength: 8)
                    undoButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LedgerColors.pocket,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .shadow(color: LedgerColors.pocketShadow, radius: 10, x: 0, y: 4)
    }

    private var messageText: some View {
        Text(verbatim: message)
            .font(AppFont.labelStrong)
            .monospacedDigit()
            .foregroundStyle(LedgerColors.onPocket)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .minimumScaleFactor(0.85)
    }

    private var undoButton: some View {
        Button(action: onUndo) {
            Text("Hoàn tác")
                .font(AppFont.labelStrong)
                .foregroundStyle(LedgerColors.onPocket)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    LedgerColors.onPocket.opacity(0.18),
                    in: Capsule()
                )
                .contentShape(Capsule())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
    }
}
