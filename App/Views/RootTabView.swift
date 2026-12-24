import SwiftData
import SwiftUI
import UIKit

enum AppTab: Hashable {
    case wallet
    case transactions
    case credits
    case report
}

struct RootTabView: View {
    @Environment(\.modelContext) private var context

    @State private var selectedTab: AppTab = Self.initialTab()
    @State private var quickEntryRouter = QuickEntryRouter.shared
    private var creditReminders: CreditReminders { CreditReminders.shared }

    private var hasUndoError: Binding<Bool> {
        Binding(
            get: { quickEntryRouter.undoErrorMessage != nil },
            set: { if !$0 { quickEntryRouter.undoErrorMessage = nil } }
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab(value: AppTab.wallet) {
                WalletView()
            } label: {
                tabLabel("Tài sản", symbol: "wallet.bifold")
            }

            Tab(value: AppTab.transactions) {
                TransactionsView()
            } label: {
                tabLabel("Giao dịch", symbol: "arrow.up.arrow.down")
            }

            Tab(value: AppTab.credits) {
                CreditsView()
            } label: {
                tabLabel("Tín dụng", symbol: "creditcard")
            }

            Tab(value: AppTab.report) {
                ReportView()
            } label: {
                tabLabel("Báo cáo", symbol: "chart.bar")
            }
        }
        .savedEntryToast(router: quickEntryRouter)
        #if DEBUG
        .overlay {
            if DemoScreen.current == .lock {
                LockView()
            }
        }
        #endif
        .sheet(item: $quickEntryRouter.target, onDismiss: {
            quickEntryRouter.handleEntrySheetDismissed(in: context)
        }) { target in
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
            if creditReminders.openedCredit != nil {
                selectedTab = .credits
            }
        }
        .onChange(of: creditReminders.openedCredit) { _, opened in
            if opened != nil {
                selectedTab = .credits
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in
            quickEntryRouter.reconcileSavedToast(in: context)
        }
        .onReceive(NotificationCenter.default.publisher(for: AssetStore.didChange)) { _ in
            quickEntryRouter.reconcileSavedToast(in: context)
        }
        .onReceive(NotificationCenter.default.publisher(for: CreditStore.didChange)) { _ in
            quickEntryRouter.reconcileSavedToast(in: context)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            quickEntryRouter.handleVoiceOverStatusChanged()
        }
    }

    /// The tab bar fills SwiftUI symbols whatever variant is asked for. A UIImage keeps its outline.
    private func tabLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(uiImage: UIImage(systemName: symbol) ?? UIImage())
        }
    }

    private static func initialTab() -> AppTab {
        #if DEBUG
        guard let screen = DemoScreen.current else { return .wallet }
        switch screen {
        case .wallet, .entry, .walletEmpty, .manyAssets,
             .goldEntry, .coinEntry, .goldHistory, .goldRing,
             .goldTrades, .goldTradeForm,
             .settings, .backup, .backupRestore, .lock, .walletHidden:
            return .wallet
        case .creditDebts, .creditLent, .creditForm, .creditDetail, .creditPay, .installment, .creditEmpty,
             .creditHidden:
            return .credits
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
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if let toast = router.savedToast {
                        SavedEntryToastBar(
                            message: toast.displayMessage,
                            onUndo: { router.undoSavedToast(in: context) },
                            onDismiss: { router.dismissSavedToast() }
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .transition(toastTransition)
                        .zIndex(1)
                    }
                }
                .animation(toastAnimation, value: router.savedToast)
            }
    }

    private var toastTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: .top).combined(with: .opacity)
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
    let onDismiss: @MainActor () -> Void

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    messageText
                    HStack(spacing: 8) {
                        undoButton
                        Spacer(minLength: 8)
                        dismissButton
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else {
                HStack(spacing: 4) {
                    messageText
                    Spacer(minLength: 4)
                    undoButton
                    dismissButton
                }
                .padding(.leading, 16)
                .padding(.trailing, 4)
                .padding(.vertical, 6)
            }
        }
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
            .accessibilityLabel(LedgerFormat.spoken(message))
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
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(AppFont.labelStrong)
                .foregroundStyle(LedgerColors.pocketSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.92, pressedOpacity: 0.75))
        .accessibilityLabel("Đóng")
    }
}
