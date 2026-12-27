import SwiftData
import SwiftUI
import UIKit

enum AppTab: Int, Hashable, CaseIterable {
    case wallet = 0
    case transactions = 1
    case credits = 2
    case report = 3

    var title: String {
        switch self {
        case .wallet: return "Tài sản"
        case .transactions: return "Giao dịch"
        case .credits: return "Tín dụng"
        case .report: return "Báo cáo"
        }
    }

    var symbol: String {
        switch self {
        case .wallet: return "wallet.bifold"
        case .transactions: return "arrow.up.arrow.down"
        case .credits: return "creditcard"
        case .report: return "chart.bar"
        }
    }

    var accessibilityPosition: String {
        "Tab \(rawValue + 1) trên 4"
    }
}

struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedTab: AppTab = Self.initialTab()
    @State private var quickEntryRouter = QuickEntryRouter.shared
    @State private var walletReselectCount = 0
    @State private var openCurrentMonthReportToken = 0
    @State private var popToRootToken: [AppTab: Int] = [:]
    @State private var isKeyboardVisible = false
    @State private var recordingOccurrence: RecurringOccurrence?

    private var reminders: Reminders { Reminders.shared }
    private var lock: AppLock { AppLock.shared }

    private var showsBottomBar: Bool { !isKeyboardVisible }

    private var rootSheetAvailable: Bool {
        quickEntryRouter.target == nil && recordingOccurrence == nil
    }

    private var canOpenShortcut: Bool {
        quickEntryRouter.hasPendingShortcut && !lock.isLocked && !lock.isCovered && rootSheetAvailable
    }

    private var hasUndoError: Binding<Bool> {
        Binding(
            get: { quickEntryRouter.undoErrorMessage != nil },
            set: { if !$0 { quickEntryRouter.undoErrorMessage = nil } }
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab(value: AppTab.wallet) {
                WalletView(
                    reselectToken: walletReselectCount,
                    onOpenReport: {
                        openCurrentMonthReportToken += 1
                        selectedTab = .report
                    }
                )
                .toolbar(.hidden, for: .tabBar)
                .background(tabBridge(for: .wallet))
            } label: {
                Text(AppTab.wallet.title)
            }

            Tab(value: AppTab.transactions) {
                TransactionsView()
                    .toolbar(.hidden, for: .tabBar)
                    .background(tabBridge(for: .transactions))
            } label: {
                Text(AppTab.transactions.title)
            }

            Tab(value: AppTab.credits) {
                CreditsView(
                    isSelected: selectedTab == .credits && rootSheetAvailable && !quickEntryRouter.hasPendingShortcut
                )
                    .toolbar(.hidden, for: .tabBar)
                    .background(tabBridge(for: .credits))
            } label: {
                Text(AppTab.credits.title)
            }

            Tab(value: AppTab.report) {
                ReportView(
                    openCurrentMonthToken: openCurrentMonthReportToken,
                    isSelected: selectedTab == .report && rootSheetAvailable
                )
                    .toolbar(.hidden, for: .tabBar)
                    .background(tabBridge(for: .report))
            } label: {
                Text(AppTab.report.title)
            }
        }
        .environment(\.bottomBarRoom, showsBottomBar ? RootBottomBar.room : 0)
        .overlay(alignment: .bottom) {
            if showsBottomBar {
                ZStack(alignment: .bottom) {
                    BottomBarFade()
                    RootBottomBar(
                        selectedTab: selectedTab,
                        onSelectTab: handleTabTap,
                        onAddEntry: {
                            QuickEntryRouter.shared.openNew()
                        }
                    )
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .savedEntryToast(router: quickEntryRouter, bottomBarVisible: showsBottomBar)
        #if DEBUG
        .overlay {
            if DemoScreen.current == .lock {
                LockView()
            }
        }
        #endif
        .sheet(item: $quickEntryRouter.target, onDismiss: {
            quickEntryRouter.handleEntrySheetDismissed(in: context)
            handleReminderRoutes()
        }) { target in
            if let capture = target.capture {
                ScreenReadingSheet(target: target, reading: capture.reading)
            } else {
                QuickEntrySheet(target: target)
            }
        }
        .sheet(item: $recordingOccurrence, onDismiss: handleReminderRoutes) { occurrence in
            RecordOccurrenceSheet(occurrence: occurrence)
        }
        .alert("Lỗi dữ liệu", isPresented: hasUndoError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(quickEntryRouter.undoErrorMessage ?? "")
        }
        .sensoryFeedback(.success, trigger: quickEntryRouter.saveFeedbackCount)
        .onAppear {
            #if DEBUG
            DemoScreen.reportReady()
            #endif
            quickEntryRouter.markViewReady()
            handleReminderRoutes()
        }
        .onChange(of: lock.isLocked) { _, _ in
            handleReminderRoutes()
        }
        .task(id: canOpenShortcut) {
            await openShortcutIfNeeded()
        }
        .onChange(of: reminders.openedCredit) { _, _ in
            handleReminderRoutes()
        }
        .onChange(of: reminders.openedRecurring) { _, _ in
            handleReminderRoutes()
        }
        .onChange(of: reminders.openedBudgets) { _, _ in
            handleReminderRoutes()
        }
        .onChange(of: reminders.openedReportMonth) { _, _ in
            handleReminderRoutes()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            setKeyboardVisible(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            setKeyboardVisible(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            setKeyboardVisible(false)
        }
        .onLedgerRefresh {
            quickEntryRouter.reconcileSavedToast(in: context)
            handleReminderRoutes()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            quickEntryRouter.handleVoiceOverStatusChanged()
        }
    }

    private func tabBridge(for tab: AppTab) -> some View {
        TabHostBridge(popToken: popToRootToken[tab, default: 0], reduceMotion: reduceMotion)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func openShortcutIfNeeded() async {
        guard canOpenShortcut else { return }
        // WaitingSection can also present a recurring editor below the root.
        do { try await reminders.waitForSheets() } catch { return }
        guard canOpenShortcut else { return }
        quickEntryRouter.openPendingShortcut()
    }

    private func handleReminderRoutes() {
        guard !lock.isLocked, rootSheetAvailable, !quickEntryRouter.hasPendingShortcut else { return }
        while let id = reminders.openedRecurring.first {
            do {
                let occurrence = try RecurringStore.occurrence(id, in: context)
                reminders.openedRecurring.removeFirst()
                selectedTab = .transactions
                recordingOccurrence = occurrence
                return
            } catch EntryError.unavailable {
                // Already handled or deleted while another form was open.
                reminders.openedRecurring.removeFirst()
            } catch {
                return
            }
        }
        if reminders.openedCredit != nil {
            selectedTab = .credits
        } else if reminders.openedBudgets || reminders.openedReportMonth != nil {
            selectedTab = .report
        }
    }

    private func handleTabTap(_ tab: AppTab) {
        if selectedTab == tab {
            if tab == .wallet {
                walletReselectCount += 1
            } else {
                popToRootToken[tab, default: 0] += 1
            }
        } else {
            selectedTab = tab
        }
    }

    private func setKeyboardVisible(_ visible: Bool) {
        guard isKeyboardVisible != visible else { return }
        if reduceMotion {
            isKeyboardVisible = visible
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                isKeyboardVisible = visible
            }
        }
    }

    private static func initialTab() -> AppTab {
        #if DEBUG
        guard let screen = DemoScreen.current else { return .wallet }
        switch screen {
        case .wallet, .entry, .walletEmpty, .manyAssets,
             .cardOpen, .cardOpenGold, .balancePage, .balancePick, .balanceCard,
             .goldEntry, .coinEntry, .goldHistory, .goldRing,
             .goldTrades, .goldTradeForm, .netWorth,
             .settings, .backup, .backupRestore, .lock, .walletHidden:
            return .wallet
        case .creditDebts, .creditLent, .creditForm, .creditDetail, .creditPay, .installment, .creditEmpty,
             .creditHidden, .screenA, .screenB, .screenUnknown, .screenCard:
            return .credits
        case .report, .reportQuarter, .reportYear, .reportCategory,
             .budgets, .budgetForm,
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

private struct BottomBarRoomKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// Height the bar covers. An inset on the tabs does not reach the lists inside them.
    var bottomBarRoom: CGFloat {
        get { self[BottomBarRoomKey.self] }
        set { self[BottomBarRoomKey.self] = newValue }
    }
}

enum ReadableColumn {
    static let maxWidth: CGFloat = 640
    static let bottomBarMaxWidth: CGFloat = 460
    static let toastMaxWidth: CGFloat = 520
}

extension View {
    /// Lets the last row of a scrolling screen come to rest above the bottom bar.
    func clearsBottomBar() -> some View {
        modifier(BottomBarClearance())
    }

    /// Centres scrolling content in a readable column on wide screens while keeping margins scrollable.
    func readableColumn(maxWidth: CGFloat = ReadableColumn.maxWidth) -> some View {
        modifier(ReadableColumnModifier(maxWidth: maxWidth))
    }
}

private struct ReadableColumnModifier: ViewModifier {
    let maxWidth: CGFloat
    @State private var width: CGFloat = 0

    private var horizontalMargin: CGFloat? {
        guard width > maxWidth else { return nil }
        return floor((width - maxWidth) / 2)
    }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { _, newWidth in
                if width != newWidth {
                    width = newWidth
                }
            }
            .contentMargins(.horizontal, horizontalMargin, for: .scrollContent)
    }
}

/// A large title sits at the screen edge, away from the centred column of a wide window.
private struct LargeTitleOnPhone: ViewModifier {
    @Environment(\.horizontalSizeClass) private var widthClass

    func body(content: Content) -> some View {
        content.navigationBarTitleDisplayMode(widthClass == .regular ? .inline : .large)
    }
}

extension View {
    func largeTitleOnPhone() -> some View { modifier(LargeTitleOnPhone()) }
}

private struct BottomBarClearance: ViewModifier {
    @Environment(\.bottomBarRoom) private var room

    func body(content: Content) -> some View {
        let cleared = content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear
                .frame(height: room)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #if DEBUG
        cleared.defaultScrollAnchor(DemoScreen.showsEnd ? .bottom : nil)
        #else
        cleared
        #endif
    }
}

private struct BottomBarFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [LedgerColors.canvas.opacity(0), LedgerColors.canvas],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 36)

            LedgerColors.canvas
                .background(LedgerColors.canvas.ignoresSafeArea(edges: .bottom))
        }
        .frame(maxWidth: .infinity)
        .frame(height: RootBottomBar.room)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct RootBottomBar: View {
    static let height: CGFloat = 66
    static let innerPadding: CGFloat = 5
    static let topGap: CGFloat = 6
    static let bottomGap: CGFloat = 4
    static let room = topGap + height + bottomGap

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let selectedTab: AppTab
    let onSelectTab: (AppTab) -> Void
    let onAddEntry: () -> Void

    private var capsuleFill: Color {
        if colorScheme == .dark {
            return Color(uiColor: UIColor(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0, alpha: 1))
        }
        return Color.white
    }

    private var capsuleStroke: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06)
    }

    private var capsuleShadow: Color {
        colorScheme == .dark ? .clear : Color.black.opacity(0.11)
    }

    private var selectionFill: Color {
        if colorScheme == .dark {
            return Color(uiColor: UIColor(red: 0x2C / 255.0, green: 0x2C / 255.0, blue: 0x2E / 255.0, alpha: 1))
        }
        return Color(uiColor: UIColor(red: 0xEF / 255.0, green: 0xEF / 255.0, blue: 0xF1 / 255.0, alpha: 1))
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                tabItem(.wallet)
                tabItem(.transactions)
            }
            .frame(maxWidth: .infinity)

            AddEntryButton(action: onAddEntry)
                .padding(.horizontal, 4)

            HStack(spacing: 2) {
                tabItem(.credits)
                tabItem(.report)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(Self.innerPadding)
        .frame(height: Self.height)
        .background(capsuleFill, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(capsuleStroke, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: capsuleShadow, radius: 12, x: 0, y: 4)
        .frame(maxWidth: ReadableColumn.bottomBarMaxWidth)
        .padding(.horizontal, 16)
        .padding(.top, Self.topGap)
        .padding(.bottom, Self.bottomGap)
        .accessibilityElement(children: .contain)
    }

    private func tabItem(_ tab: AppTab) -> some View {
        let isSelected = selectedTab == tab
        let foreground: Color = isSelected ? .primary : LedgerColors.secondaryText

        return Button {
            onSelectTab(tab)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tab.symbol)
                    .symbolVariant(.none)
                    .font(.system(size: dynamicTypeSize.isAccessibilitySize ? 22 : 19,
                                  weight: isSelected ? .medium : .regular))

                if !dynamicTypeSize.isAccessibilitySize {
                    Text(tab.title)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: .infinity)
            .background {
                if isSelected {
                    Capsule()
                        .fill(selectionFill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityValue(tab.accessibilityPosition)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityShowsLargeContentViewer {
            Label(tab.title, systemImage: tab.symbol)
        }
    }
}

private struct TabHostBridge: UIViewControllerRepresentable {
    let popToken: Int
    let reduceMotion: Bool

    func makeUIViewController(context: Context) -> BridgeController {
        let controller = BridgeController()
        controller.lastPopToken = popToken
        controller.reduceMotion = reduceMotion
        return controller
    }

    func updateUIViewController(_ controller: BridgeController, context: Context) {
        controller.reduceMotion = reduceMotion
        controller.hideSystemTabBar()
        if popToken != controller.lastPopToken {
            controller.lastPopToken = popToken
            controller.popToRoot()
        }
    }

    final class BridgeController: UIViewController {
        var lastPopToken = 0
        var reduceMotion = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isHidden = true
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            hideSystemTabBar()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            hideSystemTabBar()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            hideSystemTabBar()
        }

        func hideSystemTabBar() {
            guard let tabBarController else { return }
            if !tabBarController.isTabBarHidden {
                tabBarController.setTabBarHidden(true, animated: false)
            }
            if !tabBarController.tabBar.isHidden {
                tabBarController.tabBar.isHidden = true
            }
        }

        func popToRoot() {
            guard let nav = findNavigationController(), nav.viewControllers.count > 1 else { return }
            nav.popToRootViewController(animated: !reduceMotion)
        }

        private func findNavigationController() -> UINavigationController? {
            if let nav = navigationController {
                return nav
            }
            let root = tabBarController?.selectedViewController ?? parent
            return Self.firstNavigationController(in: root)
        }

        private static func firstNavigationController(in controller: UIViewController?) -> UINavigationController? {
            guard let controller else { return nil }
            if let nav = controller as? UINavigationController {
                return nav
            }
            for child in controller.children {
                if let found = firstNavigationController(in: child) {
                    return found
                }
            }
            return nil
        }
    }
}

private extension View {
    func savedEntryToast(router: QuickEntryRouter, bottomBarVisible: Bool) -> some View {
        modifier(SavedEntryToastOverlay(router: router, bottomBarVisible: bottomBarVisible))
    }
}

private struct SavedEntryToastOverlay: ViewModifier {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let router: QuickEntryRouter
    let bottomBarVisible: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                ZStack(alignment: .bottom) {
                    if let toast = router.savedToast {
                        SavedEntryToastBar(
                            message: toast.displayMessage,
                            onUndo: { router.undoSavedToast(in: context) },
                            onDismiss: { router.dismissSavedToast() }
                        )
                        .frame(maxWidth: ReadableColumn.toastMaxWidth)
                        .padding(.horizontal, 16)
                        .padding(.bottom, bottomBarVisible ? (RootBottomBar.height + 18) : 12)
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
            LedgerColors.action,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var messageText: some View {
        Text(verbatim: message)
            .font(AppFont.labelStrong)
            .monospacedDigit()
            .foregroundStyle(LedgerColors.onAccent)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .minimumScaleFactor(0.85)
            .accessibilityLabel(LedgerFormat.spoken(message))
    }

    private var undoButton: some View {
        Button(action: onUndo) {
            Text("Hoàn tác")
                .font(AppFont.labelStrong)
                .foregroundStyle(LedgerColors.onAccent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    LedgerColors.onAccent.opacity(0.16),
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
                .foregroundStyle(LedgerColors.onAccent.opacity(0.75))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.92, pressedOpacity: 0.75))
        .accessibilityLabel("Đóng")
    }
}
