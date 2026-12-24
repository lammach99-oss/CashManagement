import CashCore
import Combine
import SwiftData
import SwiftUI
import UIKit

struct WalletView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var assets: [AssetSnapshot] = []
    @State private var navigationPath: [GoldTradesRoute] = []
    @State private var monthSummary: MonthSummary?
    @State private var referenceNow = Date()
    @State private var sheetTarget: AmountSheetTarget?
    @State private var goldHistoryTarget: GoldHistorySheetTarget?
    @State private var showingSettings = false
    @State private var showingAddAlert = false
    @State private var newAssetName = ""
    @State private var errorMessage: String?
    @State private var saveFeedbackCount = 0
    @State private var hasSettled = false
    #if DEBUG
    @State private var didApplyDemoScreen = false
    #endif

    private var priceStore: PriceStore { PriceStore.shared }

    private var hasAnyEntered: Bool {
        assets.contains { $0.updatedAt != nil }
    }

    private var totalAmount: Int64 {
        Portfolio.total(assets.filter { $0.updatedAt != nil }.map(\.amount))
    }

    private var monthNumber: Int {
        LedgerFormat.calendar.component(.month, from: referenceNow)
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            walletContent
                .background(LedgerColors.canvas.ignoresSafeArea())
                .navigationTitle("Tài sản")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingSettings = true
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("Cài đặt")
                    }
                }
                .navigationDestination(for: GoldTradesRoute.self) { route in
                    GoldTradesView(autoOpenNewForm: route.autoOpenForm)
                }
                .alert("Thêm thẻ", isPresented: $showingAddAlert) {
                    TextField("Tên thẻ", text: $newAssetName)
                    Button("Thêm") {
                        addAsset()
                    }
                    Button("Hủy", role: .cancel) {}
                }
        }
        .sheet(item: $sheetTarget) { target in
            AmountEntrySheet(
                target: target,
                latest: assets.first { $0.id == target.id },
                onSave: saveAmount,
                onSaveHoldings: saveHoldings,
                onRename: renameAsset,
                onDelete: deleteAsset
            )
        }
        .sheet(item: $goldHistoryTarget) { target in
            GoldPriceHistorySheet(initialKind: target.kind)
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sensoryFeedback(.impact(weight: .light), trigger: saveFeedbackCount)
        .onAppear {
            reload(animate: false)
            if !hasSettled {
                Task { @MainActor in
                    hasSettled = true
                }
            }
            #if DEBUG
            applyDemoScreenIfNeeded()
            #endif
        }
        .task {
            await refreshPrices(force: false)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reload(animate: false)
                Task { @MainActor in
                    await refreshPrices(force: false)
                }
            }
        }
        .onChange(of: priceStore.isRefreshing) { _, refreshing in
            if !refreshing {
                reload(animate: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AssetStore.didChange)) { _ in
            reload(animate: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in
            reload(animate: true)
        }
        .onReceive(Publishers.Merge3(
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
            NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
        ).receive(on: DispatchQueue.main)) { _ in
            referenceNow = Date()
            reload(animate: false)
        }
    }

    @ViewBuilder
    private var walletContent: some View {
        let calendar = LedgerFormat.calendar
        if dynamicTypeSize.isAccessibilitySize {
            accessibilityWalletScroll(calendar: calendar)
        } else {
            standardWalletScroll(calendar: calendar)
        }
    }

    private func standardWalletScroll(calendar: Calendar) -> some View {
        ScrollView {
            VStack(spacing: -WalletCardButton.skirtHeight) {
                ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                    WalletCardButton(
                        asset: asset,
                        isStacked: true,
                        referenceNow: referenceNow,
                        calendar: calendar
                    ) {
                        sheetTarget = AmountSheetTarget(asset: asset)
                    }
                    .opacity(hasSettled ? 1 : 0)
                    .offset(y: (hasSettled || reduceMotion) ? 0 : 8)
                    .animation(settleAnimation(for: index), value: hasSettled)
                    .zIndex(Double(index))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, assets.isEmpty ? 0 : -WalletCardButton.skirtHeight)
        }
        // Few cards rest against the pocket instead of floating at the top.
        .defaultScrollAnchor(.bottom, for: .alignment)
        .refreshable {
            await refreshPrices(force: true)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            priceErrorBanner
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            pocketView
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
                .background {
                    // Cards slide into the pocket and must not reappear below it.
                    LedgerColors.canvas
                        .padding(.top, 40)
                        .ignoresSafeArea(edges: .bottom)
                }
        }
    }

    private func accessibilityWalletScroll(calendar: Calendar) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                    WalletCardButton(
                        asset: asset,
                        isStacked: false,
                        referenceNow: referenceNow,
                        calendar: calendar
                    ) {
                        sheetTarget = AmountSheetTarget(asset: asset)
                    }
                    .opacity(hasSettled ? 1 : 0)
                    .offset(y: (hasSettled || reduceMotion) ? 0 : 8)
                    .animation(settleAnimation(for: index), value: hasSettled)
                    .padding(.horizontal, 16)
                }

                pocketView
                    .padding(.horizontal, 8)
                    .padding(.top, 4)
            }
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .refreshable {
            await refreshPrices(force: true)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            priceErrorBanner
        }
    }

    private func settleAnimation(for index: Int) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.2)
        }
        return .easeOut(duration: 0.28).delay(Double(index) * 0.03)
    }

    @ViewBuilder
    private var priceErrorBanner: some View {
        if let priceError = priceStore.lastError {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle")
                    .accessibilityHidden(true)
                Text(verbatim: priceError)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
            }
            .font(AppFont.label)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .background(LedgerColors.canvas)
            .accessibilityElement(children: .combine)
        }
    }

    private var pocketView: some View {
        WalletPocketView(
            totalAmount: totalAmount,
            hasAnyEntered: hasAnyEntered,
            monthNumber: monthNumber,
            outgoing: monthSummary?.outgoing ?? 0,
            incoming: monthSummary?.incoming ?? 0,
            onQuickEntry: {
                QuickEntryRouter.shared.openNew()
            },
            onGoldPrice: {
                goldHistoryTarget = GoldHistorySheetTarget(kind: .sjc)
            },
            onAddCard: {
                newAssetName = ""
                showingAddAlert = true
            }
        )
    }

    @MainActor
    private func refreshPrices(force: Bool) async {
        await priceStore.refresh(force: force)
        reload(animate: true)
    }

    @MainActor
    private func reload(animate: Bool) {
        referenceNow = Date()
        let calendar = LedgerFormat.calendar
        do {
            let loadedAssets = try AssetStore.load(in: context)
            let loadedSummary = try AssetStore.monthSummary(now: referenceNow, calendar: calendar, in: context)
            let shouldAnimate = animate && !reduceMotion && loadedAssets != assets
            if shouldAnimate {
                withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                    assets = loadedAssets
                    monthSummary = loadedSummary
                }
            } else {
                assets = loadedAssets
                monthSummary = loadedSummary
            }
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func addAsset() {
        let candidate = newAssetName
        do {
            let createdID = try AssetStore.add(name: candidate, in: context)
            reload(animate: false)
            if let created = assets.first(where: { $0.id == createdID }) {
                sheetTarget = AmountSheetTarget(asset: created)
            }
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func saveAmount(id: PersistentIdentifier, entry: Int64, mode: EntryMode) throws {
        try AssetStore.apply(entry, mode: mode, id: id, in: context)
        saveFeedbackCount += 1
        reload(animate: true)
    }

    @MainActor
    private func saveHoldings(id: PersistentIdentifier, holdings: [Holding]) throws {
        try AssetStore.setHoldings(holdings, id: id, in: context)
        saveFeedbackCount += 1
        reload(animate: true)
    }

    @MainActor
    private func renameAsset(id: PersistentIdentifier, name: String) throws -> AssetSnapshot {
        try AssetStore.rename(name, id: id, in: context)
        reload(animate: true)
        guard let updated = assets.first(where: { $0.id == id }) else {
            throw AssetRenameLookupError.notFound
        }
        return updated
    }

    @MainActor
    private func deleteAsset(id: PersistentIdentifier) throws {
        try AssetStore.delete(id: id, in: context)
        reload(animate: true)
    }

    @MainActor
    private func presentError(_ message: String) {
        Task { @MainActor in
            errorMessage = message
        }
    }

    #if DEBUG
    @MainActor
    private func applyDemoScreenIfNeeded() {
        guard !didApplyDemoScreen, let screen = DemoScreen.current else { return }
        didApplyDemoScreen = true
        switch screen {
        case .entry:
            if let gold = assets.first(where: { $0.name == "Vàng" }) {
                sheetTarget = AmountSheetTarget(
                    asset: gold,
                    prefill: "100000000",
                    initialInputMode: .amount
                )
            }
        case .goldEntry:
            let gold = assets.first(where: {
                $0.holdings.contains {
                    if case .gold = $0 { return true }
                    return false
                }
            }) ?? assets.first(where: {
                !$0.isAutomatic && (
                    $0.name.localizedCaseInsensitiveContains("vàng")
                    || LedgerFormat.normalizeForSearch($0.name).contains("vang")
                )
            })
            if let gold {
                sheetTarget = AmountSheetTarget(asset: gold, initialInputMode: .quantity)
            }
        case .coinEntry:
            let coin = assets.first(where: {
                $0.holdings.contains {
                    if case .coin = $0 { return true }
                    return false
                }
            }) ?? assets.first(where: {
                let normalized = LedgerFormat.normalizeForSearch($0.name)
                return !$0.isAutomatic && (normalized.contains("crypto") || normalized.contains("coin"))
            })
            if let coin {
                sheetTarget = AmountSheetTarget(asset: coin, initialInputMode: .quantity)
            }
        case .goldHistory:
            goldHistoryTarget = GoldHistorySheetTarget(kind: .sjc)
        case .goldRing:
            goldHistoryTarget = GoldHistorySheetTarget(kind: .ring)
        case .goldTrades:
            navigationPath = [GoldTradesRoute(autoOpenForm: false)]
        case .goldTradeForm:
            navigationPath = [GoldTradesRoute(autoOpenForm: true)]
        case .settings, .backup, .backupRestore:
            showingSettings = true
        default:
            break
        }
    }
    #endif
}

private enum AssetRenameLookupError: LocalizedError {
    case notFound

    var errorDescription: String? {
        "Không tìm thấy thẻ vừa đổi tên."
    }
}

private struct WalletCardButton: View {
    static let cornerRadius: CGFloat = 16
    static let headerMinHeight: CGFloat = 64
    static let skirtHeight: CGFloat = 56

    let asset: AssetSnapshot
    let isStacked: Bool
    let referenceNow: Date
    let calendar: Calendar
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            cardContent
                .background {
                    ZStack {
                        LedgerColors.note(asset.colorIndex)
                        GuillochePattern(colorIndex: asset.colorIndex)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .shadow(color: LedgerColors.noteShadow, radius: 3, x: 0, y: -1)
                .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.985, pressedOpacity: 0.95))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
    }

    @ViewBuilder
    private var cardContent: some View {
        if isStacked {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: asset.name)
                            .font(AppFont.strong)
                            .foregroundStyle(LedgerColors.onNote)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        if let subtitle {
                            Text(verbatim: subtitle)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.onNote)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    trailingAmount
                        .layoutPriority(1)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .frame(minHeight: Self.headerMinHeight)

                Color.clear
                    .frame(height: Self.skirtHeight)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: asset.name)
                    .font(AppFont.strong)
                    .foregroundStyle(LedgerColors.onNote)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.onNote)
                        .fixedSize(horizontal: false, vertical: true)
                }

                trailingAmount
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
    }

    @ViewBuilder
    private var trailingAmount: some View {
        if asset.updatedAt != nil {
            AmountText(value: LedgerFormat.displayPlainAmount(asset.amount))
                .font(AppFont.cardAmount)
                .foregroundStyle(LedgerColors.onNote)
        } else if !asset.holdings.isEmpty {
            Text("Chưa có giá")
                .font(AppFont.labelMedium)
                .foregroundStyle(LedgerColors.onNote)
        } else {
            Text("Chưa nhập")
                .font(AppFont.labelMedium)
                .foregroundStyle(LedgerColors.onNote)
        }
    }

    private var subtitle: String? {
        if asset.updatedAt == nil {
            return asset.isAutomatic ? "Tự cập nhật" : nil
        }
        let percentText: String
        if asset.percent > 0 {
            percentText = "\(asset.percent)%"
        } else if asset.amount > 0 {
            percentText = "<1%"
        } else {
            percentText = "0%"
        }
        if asset.isAutomatic {
            return "\(percentText) · Tự cập nhật"
        }
        if !asset.holdings.isEmpty {
            if let priceDate = asset.priceDate {
                return "\(percentText) · \(LedgerFormat.priceDateTag(priceDate, now: referenceNow, calendar: calendar))"
            }
            return "\(percentText) · Chưa có giá"
        }
        return percentText
    }

    private var voiceOverLabel: String {
        if asset.updatedAt == nil {
            if !asset.holdings.isEmpty {
                return "\(asset.name), chưa có giá"
            }
            return asset.isAutomatic
                ? "\(asset.name), chưa nhập, tự cập nhật"
                : "\(asset.name), chưa nhập"
        }
        let amountSpoken = LedgerFormat.hidesAmounts
            ? LedgerFormat.maskedAmountSpoken
            : "\(LedgerFormat.plainAmount(asset.amount)) đồng"
        let percentSpoken: String
        if asset.percent > 0 {
            percentSpoken = "\(asset.percent) phần trăm"
        } else if asset.amount > 0 {
            percentSpoken = "dưới 1 phần trăm"
        } else {
            percentSpoken = "0 phần trăm"
        }
        if asset.isAutomatic {
            return "\(asset.name), \(amountSpoken), \(percentSpoken), tự cập nhật"
        }
        if !asset.holdings.isEmpty {
            if let priceDate = asset.priceDate {
                let priceSpoken = LedgerFormat.priceDateSpoken(priceDate, now: referenceNow, calendar: calendar)
                return "\(asset.name), \(amountSpoken), \(percentSpoken), \(priceSpoken)"
            }
            return "\(asset.name), \(amountSpoken), \(percentSpoken), chưa có giá"
        }
        return "\(asset.name), \(amountSpoken), \(percentSpoken)"
    }
}

private struct WalletPocketView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let totalAmount: Int64
    let hasAnyEntered: Bool
    let monthNumber: Int
    let outgoing: Int64
    let incoming: Int64
    let onQuickEntry: () -> Void
    let onGoldPrice: () -> Void
    let onAddCard: () -> Void

    var body: some View {
        PocketContainer {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tổng tài sản")
                            .font(AppFont.labelMedium)
                            .foregroundStyle(LedgerColors.pocketSecondary)

                        AmountText(value: LedgerFormat.displayAmount(totalAmount))
                            .font(AppFont.hero)
                            .foregroundStyle(LedgerColors.onPocket)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: totalAmount)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)

                    PrivacyEyeButton()
                        .padding(.top, -8)
                        .padding(.trailing, -10)
                }

                Group {
                    if hasAnyEntered {
                        monthFigures
                    } else {
                        Text("Chạm vào một thẻ để nhập số tiền.")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.pocketSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 18)

                actionRow
                    .padding(.top, 14)
            }
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                pocketActionButton(
                    symbol: "plus",
                    title: "Nhập giao dịch",
                    isPrimary: true,
                    action: onQuickEntry
                )
                pocketActionButton(
                    symbol: "chart.line.uptrend.xyaxis",
                    title: "Giá vàng",
                    isPrimary: false,
                    action: onGoldPrice
                )
                pocketActionButton(
                    symbol: "rectangle.stack.badge.plus",
                    title: "Thêm thẻ",
                    isPrimary: false,
                    action: onAddCard
                )
            }
        } else {
            HStack(spacing: 8) {
                pocketActionButton(
                    symbol: "plus",
                    title: "Nhập giao dịch",
                    isPrimary: true,
                    action: onQuickEntry
                )
                pocketActionButton(
                    symbol: "chart.line.uptrend.xyaxis",
                    title: "Giá vàng",
                    isPrimary: false,
                    action: onGoldPrice
                )
                pocketActionButton(
                    symbol: "rectangle.stack.badge.plus",
                    title: "Thêm thẻ",
                    isPrimary: false,
                    action: onAddCard
                )
            }
        }
    }

    private func pocketActionButton(
        symbol: String,
        title: String,
        isPrimary: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let foreground: Color = isPrimary ? LedgerColors.pocket : LedgerColors.onPocket
        let background: Color = isPrimary ? LedgerColors.onPocket : LedgerColors.onPocket.opacity(0.14)

        return Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(AppFont.labelStrong)
                    .frame(minHeight: 18)
                    .accessibilityHidden(true)
                Text(title)
                    .font(isPrimary ? AppFont.captionStrong : AppFont.caption)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(
                background,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.88))
    }

    @ViewBuilder
    private var monthFigures: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                outgoingColumn
                incomingColumn
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    outgoingColumn
                    Spacer(minLength: 12)
                    incomingColumn
                }
                VStack(alignment: .leading, spacing: 12) {
                    outgoingColumn
                    incomingColumn
                }
            }
        }
    }

    private var outgoingColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "Chi tháng \(monthNumber)")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.displayAmount(outgoing))
                .font(AppFont.strong)
                .foregroundStyle(outgoing > 0 ? LedgerColors.pocketMoneyOut : LedgerColors.pocketSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var incomingColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "Nhận tháng \(monthNumber)")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.displayAmount(incoming))
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.pocketMoneyIn)
        }
        .accessibilityElement(children: .combine)
    }
}
