import CashCore
import SwiftData
import SwiftUI
import UIKit

enum WalletRoute: Hashable {
    case goldTrades(GoldTradesRoute)
    case transaction(NoticeSnapshot)
    case netWorth
}

struct WalletView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var closedCardHeight: CGFloat = 122
    @ScaledMetric(relativeTo: .body) private var stripStep: CGFloat = 56
    @AccessibilityFocusState private var focusedCardID: PersistentIdentifier?

    let reselectToken: Int
    let onOpenReport: () -> Void

    @State private var assets: [AssetSnapshot] = []
    @State private var loadedRevision: Int?
    @State private var firstGoldLinkCardID: PersistentIdentifier?
    @State private var navigationPath: [WalletRoute] = []
    @State private var monthSummary: PeriodTotals?
    @State private var creditTotals: CreditTotals?
    @State private var referenceNow = Date()
    @State private var openedCardID: PersistentIdentifier?
    @State private var detailVisible = false
    @State private var openedScrollY: CGFloat = 0
    @State private var scrollY: CGFloat = 0
    @State private var contentTop: CGFloat = 0
    @Environment(\.bottomBarRoom) private var bottomBarRoom
    @State private var stackOriginY: CGFloat = 0
    @GestureState private var cardDrag = CardDragState()
    @State private var lastCardDrag = Date.distantPast
    @State private var cardTransition: Task<Void, Never>?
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

    init(reselectToken: Int = 0, onOpenReport: @escaping () -> Void = {}) {
        self.reselectToken = reselectToken
        self.onOpenReport = onOpenReport
    }

    private var priceStore: PriceStore { PriceStore.shared }
    private var privacy: Privacy { Privacy.shared }

    private var hasAnyEntered: Bool {
        assets.contains { $0.updatedAt != nil }
    }

    private var totalAmount: Int64 {
        Portfolio.total(assets.filter { $0.updatedAt != nil }.map(\.amount))
    }

    private var monthNumber: Int {
        LedgerFormat.calendar.component(.month, from: referenceNow)
    }

    private var isCardOpen: Bool {
        openedAsset != nil
    }

    private var openedAsset: AssetSnapshot? {
        guard let openedCardID else { return nil }
        return assets.first { $0.id == openedCardID }
    }

    private var openedCardHeight: CGFloat {
        max(212, closedCardHeight + 90)
    }

    private var stackTotalHeight: CGFloat {
        guard !assets.isEmpty else { return 0 }
        return CGFloat(assets.count - 1) * stripStep + closedCardHeight
    }

    private var cardSpring: Animation {
        .spring(duration: 0.45, bounce: 0.0)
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
                .largeTitleOnPhone()
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if isCardOpen {
                            Button("Xong") {
                                closeCard()
                            }
                            .fontWeight(.semibold)
                        } else {
                            Button {
                                #if DEBUG
                                if DemoScreen.current != nil { return }
                                #endif
                                privacy.hidesAmounts.toggle()
                            } label: {
                                Image(systemName: LedgerFormat.hidesAmounts ? "eye.slash" : "eye")
                                    .symbolVariant(.none)
                            }
                            .accessibilityLabel(LedgerFormat.hidesAmounts ? "Hiện số tiền" : "Che số tiền")

                            Button {
                                showingSettings = true
                            } label: {
                                Image(systemName: "gearshape")
                                    .symbolVariant(.none)
                            }
                            .accessibilityLabel("Cài đặt")
                        }
                    }
                }
                .navigationDestination(for: WalletRoute.self) { route in
                    switch route {
                    case .goldTrades(let goldRoute):
                        GoldTradesView(autoOpenNewForm: goldRoute.autoOpenForm)
                    case .transaction(let initial):
                        TransactionDetailView(
                            initialSnapshot: initial,
                            calendar: LedgerFormat.calendar,
                            onReprocess: { id in
                                try NoticeSnapshotQueries.reprocess(id: id, in: context)
                            },
                            onDelete: { id in
                                try NoticeSnapshotQueries.delete(id: id, in: context)
                            }
                        )
                    case .netWorth:
                        NetWorthView()
                    }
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
        .onLedgerRefresh {
            reload(animate: hasSettled)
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
            await priceStore.refresh(force: false)
        }
        .onChange(of: reselectToken) { _, _ in
            if !navigationPath.isEmpty {
                navigationPath.removeAll()
            }
            if openedCardID != nil {
                closeCard()
            }
        }
    }

    @ViewBuilder
    private var walletContent: some View {
        #if DEBUG
        switch DemoScreen.variant {
        case .chartGold, .chartCoin, .chartFund, .chartNoCapital, .chartBank:
            ScrollViewReader { proxy in
                walletScroll
                    .task(id: openedCardID) {
                        guard let openedCardID else { return }
                        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                        proxy.scrollTo(AssetPerformanceSection.Anchor(id: openedCardID), anchor: .top)
                    }
            }
        default:
            walletScroll
        }
        #else
        walletScroll
        #endif
    }

    @ViewBuilder
    private var walletScroll: some View {
        if dynamicTypeSize.isAccessibilitySize {
            accessibilityWalletScroll
        } else {
            standardWalletScroll
        }
    }

    private var accessibilityWalletScroll: some View {
        let calendar = LedgerFormat.calendar
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let opened = openedAsset,
                   let openedIndex = assets.firstIndex(where: { $0.id == opened.id }) {
                    WalletCardView(
                        asset: opened,
                        index: openedIndex,
                        isStacked: false,
                        isExpanded: true,
                        referenceNow: referenceNow,
                        calendar: calendar
                    ) {
                        closeCard()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .accessibilityFocused($focusedCardID, equals: opened.id)

                    WalletCardDetail(
                        asset: opened,
                        referenceNow: referenceNow,
                        embedsScrollView: false,
                        canLinkFirstGoldTrade: opened.id == firstGoldLinkCardID,
                        onEditAmount: {
                            sheetTarget = AmountSheetTarget(asset: opened)
                        },
                        onRefreshPrices: {
                            await priceStore.refresh(force: true)
                        },
                        onMissingCard: {
                            closeCard(animated: false)
                        }
                    )
                    .opacity(detailVisible ? 1 : 0)
                    .padding(.top, 16)
                } else {
                    overviewHeader
                        .padding(.horizontal, 20)

                    if let priceError = priceStore.lastError {
                        priceErrorRow(priceError)
                            .padding(.horizontal, 20)
                            .padding(.top, 10)
                    }

                    VStack(spacing: 12) {
                        ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                            WalletCardView(
                                asset: asset,
                                index: index,
                                isStacked: false,
                                isExpanded: false,
                                referenceNow: referenceNow,
                                calendar: calendar
                            ) {
                                openCard(asset)
                            }
                            .accessibilityFocused($focusedCardID, equals: asset.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 20)

                    walletBottomActions
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .readableColumn()
        .clearsBottomBar()
        .refreshable {
            await priceStore.refresh(force: true)
        }
        .accessibilityAction(.escape) {
            if isCardOpen {
                closeCard()
            }
        }
    }

    private var standardWalletScroll: some View {
        let calendar = LedgerFormat.calendar
        return GeometryReader { viewport in
            // An opened card reaches the edge of the screen, behind the bar.
            let columnWidth = min(viewport.size.width, ReadableColumn.maxWidth)
            let screenBottom = viewport.frame(in: .global).maxY + viewport.safeAreaInsets.bottom
            let visibleHeight = max(0, screenBottom - contentTop - scrollY)
            let openedCardTopY = openedScrollY + 4
            let detailOriginY = openedCardTopY + openedCardHeight + 16
            let detailHeight = max(180, visibleHeight - (openedCardHeight + 20))
            let dragOffset = isCardOpen ? cardDrag.offset : 0
            let dragDetailFade: Double = isCardOpen ? Double(max(0, 1 - max(0, dragOffset) / 160)) : 1

            ScrollView {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        overviewHeader
                            .padding(.horizontal, 20)
                            .opacity(isCardOpen ? 0 : 1)
                            .allowsHitTesting(!isCardOpen)

                        if let priceError = priceStore.lastError {
                            priceErrorRow(priceError)
                                .padding(.horizontal, 20)
                                .padding(.top, 10)
                                .opacity(isCardOpen ? 0 : 1)
                                .allowsHitTesting(!isCardOpen)
                        }

                        Color.clear
                            .frame(height: stackTotalHeight)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.frame(in: .named("walletScroll")).minY
                            } action: { _, newY in
                                stackOriginY = newY
                            }
                            .padding(.top, 20)

                        walletBottomActions
                            .padding(.horizontal, 16)
                            .padding(.top, 16)
                            .opacity(isCardOpen ? 0 : 1)
                            .allowsHitTesting(!isCardOpen)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                    .accessibilityHidden(isCardOpen)

                    if let opened = openedAsset {
                        WalletCardDetail(
                            asset: opened,
                            referenceNow: referenceNow,
                            embedsScrollView: true,
                            bottomRoom: bottomBarRoom + viewport.safeAreaInsets.bottom,
                            canLinkFirstGoldTrade: opened.id == firstGoldLinkCardID,
                            onEditAmount: {
                                sheetTarget = AmountSheetTarget(asset: opened)
                            },
                            onRefreshPrices: {
                                await priceStore.refresh(force: true)
                            },
                            onMissingCard: {
                                closeCard(animated: false)
                            }
                        )
                        .frame(height: detailHeight)
                        .padding(.top, detailOriginY)
                        .opacity(detailVisible ? dragDetailFade : 0)
                        .offset(y: (detailVisible ? 0 : (reduceMotion ? 0 : 24)) + max(0, dragOffset) * 0.3)
                        .animation(cardDrag.isDragging || reduceMotion ? nil : cardSpring, value: dragOffset)
                        .allowsHitTesting(isCardOpen)
                        .transition(.opacity)
                        .zIndex(20)
                    }

                    ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                        let isThisOpen = openedCardID == asset.id
                        let yPosition = cardOffsetY(
                            index: index,
                            isThisOpen: isThisOpen,
                            openedCardTopY: openedCardTopY,
                            viewportHeight: visibleHeight
                        )
                        let settleOffset: CGFloat = (hasSettled || reduceMotion || isCardOpen) ? 0 : 8

                        WalletCardView(
                            asset: asset,
                            index: index,
                            isStacked: !isCardOpen,
                            isExpanded: isThisOpen,
                            referenceNow: referenceNow,
                            calendar: calendar
                        ) {
                            // Lifting the finger after a drag must not count as a tap.
                            guard !cardDrag.isDragging, abs(Date().timeIntervalSince(lastCardDrag)) > 0.15 else { return }
                            if isThisOpen {
                                closeCard()
                            } else {
                                openCard(asset)
                            }
                        }
                        .frame(height: isThisOpen ? openedCardHeight : closedCardHeight)
                        .padding(.horizontal, 16)
                        .opacity(cardOpacity(isThisOpen: isThisOpen))
                        .offset(y: yPosition + settleOffset + (isThisOpen ? dragOffset : 0))
                        .animation(isCardOpen ? nil : settleAnimation(for: index), value: hasSettled)
                        .animation(cardDrag.isDragging || reduceMotion ? nil : cardSpring, value: dragOffset)
                        .allowsHitTesting(!isCardOpen || isThisOpen)
                        .zIndex(isThisOpen ? 100 : Double(index))
                        .simultaneousGesture(
                            cardDragGesture,
                            including: isThisOpen ? .all : .subviews
                        )
                        .accessibilityHidden(isCardOpen && !isThisOpen)
                        .accessibilityFocused($focusedCardID, equals: asset.id)
                    }
                }
                .frame(
                    minWidth: columnWidth,
                    maxWidth: columnWidth,
                    minHeight: isCardOpen ? (openedScrollY + visibleHeight) : 0,
                    alignment: .topLeading
                )
                .coordinateSpace(name: "walletScroll")
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).minY
                } action: { _, newTop in
                    contentTop = newTop
                }
            }
            .readableColumn()
            .clearsBottomBar()
            .scrollDisabled(isCardOpen)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, geo.contentOffset.y + geo.contentInsets.top)
            } action: { _, newY in
                scrollY = newY
            }
            .refreshable {
                guard !isCardOpen else { return }
                await priceStore.refresh(force: true)
            }
            .accessibilityAction(.escape) {
                if isCardOpen {
                    closeCard()
                }
            }
        }
    }

    private func cardOpacity(isThisOpen: Bool) -> Double {
        if isCardOpen {
            return isThisOpen ? 1 : 0
        }
        return hasSettled ? 1 : 0
    }

    private func cardOffsetY(
        index: Int,
        isThisOpen: Bool,
        openedCardTopY: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        let closedY = stackOriginY + CGFloat(index) * stripStep
        guard isCardOpen else {
            return closedY
        }
        if isThisOpen {
            return openedCardTopY
        }
        if reduceMotion {
            return closedY
        }
        let openIndex = assets.firstIndex { $0.id == openedCardID } ?? 0
        let sinkOrder = index < openIndex ? index : max(0, index - 1)
        return openedCardTopY + viewportHeight + 48 + CGFloat(sinkOrder) * 4
    }

    private var cardDragGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($cardDrag) { value, state, _ in
                let dy = value.translation.height
                let dx = value.translation.width
                if !state.isDragging {
                    guard abs(dy) > abs(dx) else { return }
                    state.isDragging = true
                }
                if reduceMotion {
                    state.offset = max(0, dy * 0.25)
                } else {
                    state.offset = dy >= 0 ? dy : dy * 0.18
                }
            }
            .onEnded { value in
                lastCardDrag = Date()
                let end = value.translation
                guard abs(end.height) > abs(end.width) else { return }
                if end.height > 88 || value.predictedEndTranslation.height > 220 {
                    closeCard()
                }
            }
    }

    private var overviewHeader: some View {
        let totalText = LedgerFormat.displayAmount(totalAmount)
        return VStack(alignment: .leading, spacing: 0) {
            AmountText(value: totalText, smallerCurrency: true)
                .font(AppFont.hero)
                .foregroundStyle(.primary)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: totalAmount)
                .accessibilityLabel("Tổng tài sản, \(LedgerFormat.spoken(totalText))")

            if let creditTotals, creditTotals.debts != 0 || creditTotals.lent != 0 {
                netAfterDebtLine(net: creditTotals.net)
                    .padding(.top, 6)
            }

            NavigationLink(value: WalletRoute.netWorth) {
                HStack(spacing: 4) {
                    Text("Biến động")
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.secondaryText)
                    Image(systemName: "chevron.right")
                        .symbolVariant(.none)
                        .font(AppFont.caption.weight(.semibold))
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Biến động tài sản")
            .accessibilityHint("Mở biểu đồ biến động tài sản")

            if assets.contains(where: \.hasUnpricedHolding) {
                Text("Chưa tính tài sản chưa có giá")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
            }

            if !hasAnyEntered {
                Text("Chạm vào một thẻ để nhập số tiền.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }

            MonthOverviewButton(
                monthNumber: monthNumber,
                summary: monthSummary,
                action: onOpenReport
            )
            .padding(.top, hasAnyEntered ? 4 : 18)

            AllocationRing(assets: assets)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func netAfterDebtLine(net: Int64) -> some View {
        let plainNet = LedgerFormat.netPlainAmount(net)
        let spokenNet = LedgerFormat.spoken("Sau khi trừ nợ \(LedgerFormat.balanceAmount(net))")

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sau khi trừ nợ")
                        .font(AppFont.table)
                        .foregroundStyle(LedgerColors.secondaryText)
                    AmountText(value: plainNet)
                        .font(AppFont.tableStrong)
                        .foregroundStyle(.primary)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Sau khi trừ nợ")
                        .font(AppFont.table)
                        .foregroundStyle(LedgerColors.secondaryText)
                    Text(verbatim: plainNet)
                        .font(AppFont.tableStrong)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenNet)
    }

    private func priceErrorRow(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .symbolVariant(.none)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(AppFont.label)
        .foregroundStyle(LedgerColors.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var walletBottomActions: some View {
        SecondaryButtonPair(
            leading: .init(
                title: "Giá vàng",
                symbol: "chart.line.uptrend.xyaxis",
                action: {
                    goldHistoryTarget = GoldHistorySheetTarget(kind: .sjc)
                }
            ),
            trailing: .init(
                title: "Thêm thẻ",
                symbol: "plus",
                action: {
                    newAssetName = ""
                    showingAddAlert = true
                }
            )
        )
    }

    private func openCard(_ asset: AssetSnapshot, animated: Bool = true) {
        openedScrollY = scrollY
        cardTransition?.cancel()
        let targetID = asset.id
        if !animated {
            openedCardID = targetID
            detailVisible = true
        } else if reduceMotion {
            detailVisible = false
            openedCardID = targetID
            cardTransition = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                withAnimation(.easeInOut(duration: 0.2)) { detailVisible = true }
            }
        } else {
            detailVisible = false
            withAnimation(cardSpring) {
                openedCardID = targetID
            }
            withAnimation(cardSpring.delay(0.10)) {
                if openedCardID == targetID {
                    detailVisible = true
                }
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            if openedCardID == targetID {
                focusedCardID = targetID
            }
        }
    }

    private func closeCard(animated: Bool = true) {
        let previousID = openedCardID
        cardTransition?.cancel()
        if !animated {
            detailVisible = false
            openedCardID = nil
        } else if reduceMotion {
            withAnimation(.easeOut(duration: 0.16)) {
                detailVisible = false
            }
            cardTransition = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                openedCardID = nil
                focusedCardID = previousID
            }
            return
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                detailVisible = false
            }
            withAnimation(cardSpring) {
                openedCardID = nil
            }
        }
        if let previousID {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(180))
                if openedCardID == nil {
                    focusedCardID = previousID
                }
            }
        }
    }

    private func settleAnimation(for index: Int) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.2)
        }
        return .easeOut(duration: 0.28).delay(Double(index) * 0.03)
    }

    @MainActor
    private func reload(animate: Bool) {
        // Add and rename need the updated snapshot before the next SwiftUI render.
        guard loadedRevision != AfterSave.revision else { return }
        loadedRevision = AfterSave.revision
        referenceNow = Date()
        let calendar = LedgerFormat.calendar
        do {
            let loadedAssets = try AssetStore.load(in: context)
            let storedByOrder = try context.fetch(
                FetchDescriptor<StoredAsset>(sortBy: [SortDescriptor(\.sortOrder)])
            )
            let computedFirstGoldLinkID: PersistentIdentifier?
            if storedByOrder.contains(where: { $0.usesGoldTrades }) {
                computedFirstGoldLinkID = nil
            } else {
                computedFirstGoldLinkID = storedByOrder.first { asset in
                    guard !asset.isAutomatic, let holdings = try? asset.holdings() else { return false }
                    return holdings.coinIDs.isEmpty && holdings.contains {
                        if case .gold = $0 { return true }
                        return false
                    }
                }?.persistentModelID
            }
            let loadedSummary = try AssetStore.monthSummary(now: referenceNow, calendar: calendar, in: context)
            let creditCount = try context.fetchCount(FetchDescriptor<StoredCredit>())
            let loadedCreditTotals: CreditTotals? = creditCount > 0 ? try CreditStore.totals(in: context) : nil
            let openStillExists = openedCardID.map { id in loadedAssets.contains { $0.id == id } } ?? true

            let applyState = {
                assets = loadedAssets
                firstGoldLinkCardID = computedFirstGoldLinkID
                monthSummary = loadedSummary
                creditTotals = loadedCreditTotals
                if !openStillExists {
                    openedCardID = nil
                    detailVisible = false
                    cardTransition?.cancel()
                }
            }

            let shouldAnimate = animate && !reduceMotion && loadedAssets != assets && !isCardOpen
            if shouldAnimate {
                withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                    applyState()
                }
            } else {
                applyState()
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
    private func saveAmount(id: PersistentIdentifier, entry: Int64, mode: EntryMode, moneyMoved: Int64?) throws {
        try AssetStore.apply(entry, mode: mode, id: id, moneyMoved: moneyMoved, in: context)
        saveFeedbackCount += 1
    }

    @MainActor
    private func saveHoldings(id: PersistentIdentifier, holdings: [Holding], moneyMoved: Int64?) throws {
        try AssetStore.setHoldings(holdings, id: id, moneyMoved: moneyMoved, in: context)
        saveFeedbackCount += 1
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
        if openedCardID == id {
            closeCard(animated: false)
        }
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
        guard !didApplyDemoScreen, let screen = DemoScreen.variant else { return }
        didApplyDemoScreen = true
        switch screen {
        case .chartCoin, .capitalForm:
            if let coin = assets.first(where: { !$0.holdings.coinIDs.isEmpty }) {
                openCard(coin, animated: false)
            }
        case .chartFund, .chartNoCapital:
            let name = screen == .chartNoCapital ? "Tiết kiệm" : "Quỹ mở"
            if let card = assets.first(where: { $0.name == name }) {
                openCard(card, animated: false)
            }
        case .amountMoved:
            if let fund = assets.first(where: { $0.name == "Quỹ mở" }) {
                sheetTarget = AmountSheetTarget(asset: fund, prefill: "2000000")
            }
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
            navigationPath = [.goldTrades(GoldTradesRoute(autoOpenForm: false))]
        case .goldTradeForm:
            navigationPath = [.goldTrades(GoldTradesRoute(autoOpenForm: true))]
        case .balanceCard:
            if let target = assets.first(where: { $0.role == .cash }) {
                openCard(target, animated: false)
            }
        case .cardOpen, .chartBank:
            if let target = assets.first(where: { $0.isAutomatic }) ?? assets.first {
                openCard(target, animated: false)
            }
        case .cardOpenGold, .chartGold:
            let gold = assets.first(where: { $0.usesGoldTrades })
                ?? assets.first(where: {
                    $0.holdings.contains {
                        if case .gold = $0 { return true }
                        return false
                    }
                })
                ?? assets.first(where: { $0.name == "Vàng" })
            if let gold {
                openCard(gold, animated: false)
            }
        case .settings, .backup, .backupRestore:
            showingSettings = true
        case .netWorth:
            navigationPath = [.netWorth]
        default:
            break
        }
    }
    #endif
}

private struct CardDragState: Equatable {
    var isDragging = false
    var offset: CGFloat = 0
}

private enum AssetRenameLookupError: LocalizedError {
    case notFound

    var errorDescription: String? {
        "Không tìm thấy thẻ vừa đổi tên."
    }
}

private struct MonthOverviewButton: View {
    let monthNumber: Int
    let summary: PeriodTotals?
    let action: () -> Void

    private var incoming: Int64 { summary?.incoming ?? 0 }
    private var outgoing: Int64 { summary?.outgoing ?? 0 }
    private var remaining: Int64 { summary?.net ?? 0 }
    private var hasActivity: Bool { summary?.hasCountedItems == true }

    private var incomingText: String {
        LedgerFormat.displayPlainAmount(incoming)
    }

    private var outgoingText: String {
        LedgerFormat.displayPlainAmount(outgoing)
    }

    private var remainingText: String {
        LedgerFormat.netPlainAmount(remaining)
    }

    private var incomingColor: Color {
        incoming > 0 ? LedgerColors.moneyIn : LedgerColors.secondaryText
    }

    private var outgoingColor: Color {
        outgoing > 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText
    }

    private var remainingColor: Color {
        guard hasActivity else { return LedgerColors.secondaryText }
        return remaining < 0 ? LedgerColors.moneyOut : .primary
    }

    private var voiceOverSentence: String {
        let sentence = "Tháng \(monthNumber), thu nhập \(LedgerFormat.displayAmount(incoming)), chi tiêu \(LedgerFormat.displayAmount(outgoing)), còn lại \(LedgerFormat.balanceAmount(remaining))."
        return LedgerFormat.spoken(sentence)
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(verbatim: "Tháng \(monthNumber)")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(AppFont.caption.weight(.semibold))
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }

                WalletFigures(items: [
                    .init("Thu nhập", incomingText, incomingColor),
                    .init("Chi tiêu", outgoingText, outgoingColor),
                    .init("Còn lại", remainingText, remainingColor)
                ])
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.99, pressedOpacity: 0.8))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverSentence)
        .accessibilityHint("Mở Báo cáo")
    }
}

struct WalletFigures: View {
    struct Item {
        let label: String
        let value: String
        let color: Color
        let edit: (() -> Void)?

        var spoken: String {
            if value == "–" { return "\(label), chưa có dữ liệu" }
            let unit = value == LedgerFormat.maskedAmount || value.hasSuffix("%") ? "" : " đồng"
            return LedgerFormat.spoken("\(label), \(value)\(unit)")
        }

        init(_ label: String, _ value: String, _ color: Color, edit: (() -> Void)? = nil) {
            self.label = label
            self.value = value
            self.color = color
            self.edit = edit
        }
    }

    let items: [Item]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items.indices, id: \.self) { index in
                    if index > 0 {
                        Rectangle().fill(LedgerColors.separator).frame(height: 0.5)
                    }
                    figure(items[index])
                }
            }
        } else {
            HStack(alignment: .top, spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    if index > 0 {
                        Rectangle().fill(LedgerColors.separator).frame(width: 0.5)
                    }
                    figure(items[index])
                        .padding(.leading, index == 0 ? 0 : 12)
                        .padding(.trailing, index == items.count - 1 ? 0 : index == 0 ? 10 : 12)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func figure(_ item: Item) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let content = VStack(alignment: .leading, spacing: stacked ? 2 : 3) {
            Text(item.label)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .lineLimit(stacked ? nil : 1)
            if stacked {
                AmountText(value: item.value)
                    .font(AppFont.strong)
                    .foregroundStyle(item.color)
            } else {
                Text(verbatim: item.value)
                    .font(AppFont.strong)
                    .monospacedDigit()
                    .foregroundStyle(item.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.spoken)

        if let edit = item.edit {
            Button(action: edit) {
                content.frame(minHeight: 44, alignment: .topLeading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Sửa vốn")
        } else {
            content
        }
    }
}

private struct WalletCardView: View {
    static let cornerRadius: CGFloat = 14

    private static let coinSymbols: [String: String] = Dictionary(
        uniqueKeysWithValues: Coins.all.map { ($0.id, $0.symbol) }
    )

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let asset: AssetSnapshot
    let index: Int
    let isStacked: Bool
    let isExpanded: Bool
    let referenceNow: Date
    let calendar: Calendar
    let action: () -> Void

    private var expandedAmountScale: CGFloat {
        switch dynamicTypeSize {
        case .xSmall, .small, .medium, .large:
            return 1.65
        case .xLarge:
            return 1.5
        case .xxLarge:
            return 1.38
        case .xxxLarge:
            return 1.25
        default:
            return 1.0
        }
    }

    var body: some View {
        Button(action: action) {
            cardContent
                .frame(maxWidth: .infinity, maxHeight: dynamicTypeSize.isAccessibilitySize ? nil : .infinity, alignment: .topLeading)
                .background {
                    ZStack {
                        LedgerColors.note(asset.colorIndex)
                        GuillochePattern(colorIndex: asset.colorIndex)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.28), Color.clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .shadow(
                    color: isStacked && index > 0 ? LedgerColors.noteShadow : .clear,
                    radius: isStacked && index > 0 ? 4 : 0,
                    x: 0,
                    y: isStacked && index > 0 ? -2 : 0
                )
                .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: isExpanded ? 0.992 : 0.985, pressedOpacity: 0.96))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
        .accessibilityHint(isExpanded ? "Đóng thẻ" : "Mở thẻ")
    }

    @ViewBuilder
    private var cardContent: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: asset.name)
                    .font(AppFont.strong)
                    .foregroundStyle(LedgerColors.onNote)
                    .fixedSize(horizontal: false, vertical: true)

                trailingAmount(large: isExpanded)

                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        } else {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: asset.name)
                            .font(AppFont.strong)
                            .foregroundStyle(LedgerColors.onNote)
                            .lineLimit(isExpanded ? 2 : 1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !isExpanded {
                            trailingAmount(large: false)
                                .hidden()
                                .layoutPriority(1)
                        }
                    }

                    if let subtitle {
                        Text(verbatim: subtitle)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                            .lineLimit(isExpanded ? 2 : 1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)

                trailingAmount(large: false)
                    .scaleEffect(isExpanded ? expandedAmountScale : 1.0, anchor: .bottomTrailing)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: isExpanded ? .bottomTrailing : .topTrailing
                    )
                    .padding(.top, 12)
                    .padding(.bottom, 18)
                    .padding(.horizontal, 18)
            }
        }
    }

    @ViewBuilder
    private func trailingAmount(large: Bool) -> some View {
        if asset.updatedAt != nil {
            if dynamicTypeSize.isAccessibilitySize {
                AmountText(value: LedgerFormat.displayPlainAmount(asset.amount))
                    .font(large ? AppFont.hero : AppFont.cardAmount)
                    .foregroundStyle(LedgerColors.onNote)
            } else {
                Text(verbatim: LedgerFormat.displayPlainAmount(asset.amount))
                    .font(large ? AppFont.hero : AppFont.cardAmount)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.onNote)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
        } else if !asset.holdings.isEmpty {
            Text("Chưa có giá")
                .font(AppFont.labelMedium)
                .foregroundStyle(LedgerColors.onNote)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        } else {
            Text("Chưa nhập")
                .font(AppFont.labelMedium)
                .foregroundStyle(LedgerColors.onNote)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        }
    }

    private var holdingsDetail: String? {
        guard !asset.holdings.isEmpty else { return nil }
        if LedgerFormat.hidesAmounts {
            return LedgerFormat.maskedAmount
        }
        var parts: [String] = []
        for holding in asset.holdings {
            switch holding {
            case .gold(let chi):
                parts.append("\(Quantity.text(chi)) chỉ")
            case .coin(let id, let quantity):
                let symbol = Self.coinSymbols[id] ?? id.uppercased()
                parts.append("\(Quantity.text(quantity)) \(symbol)")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private var automaticDetail: String? {
        guard asset.isAutomatic else { return nil }
        guard let updatedAt = asset.updatedAt else {
            return "Tự cập nhật"
        }
        if calendar.isDate(updatedAt, inSameDayAs: referenceNow) {
            return "tự cập nhật lúc \(LedgerFormat.time(updatedAt, calendar: calendar))"
        }
        return "tự cập nhật \(LedgerFormat.dayMonth(updatedAt, calendar: calendar))"
    }

    private var subtitle: String? {
        var parts: [String] = []
        if asset.updatedAt != nil {
            if LedgerFormat.hidesAmounts {
                parts.append(LedgerFormat.maskedAmount)
            } else if asset.percent > 0 {
                parts.append("\(asset.percent)%")
            } else if asset.amount > 0 {
                parts.append("<1%")
            } else {
                parts.append("0%")
            }
        }
        if let holdingsDetail {
            parts.append(holdingsDetail)
        } else if let automaticDetail {
            parts.append(automaticDetail)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private var voiceOverLabel: String {
        if asset.updatedAt == nil {
            var parts = [asset.name]
            if let holdingsDetail {
                parts.append(LedgerFormat.spoken(holdingsDetail))
                parts.append("chưa có giá")
            } else {
                parts.append("chưa nhập")
                if asset.isAutomatic {
                    parts.append("tự cập nhật")
                }
            }
            return parts.joined(separator: ", ")
        }
        let amountSpoken = LedgerFormat.hidesAmounts
            ? LedgerFormat.maskedAmountSpoken
            : "\(LedgerFormat.plainAmount(asset.amount)) đồng"
        let percentSpoken: String
        if LedgerFormat.hidesAmounts {
            percentSpoken = LedgerFormat.maskedAmountSpoken
        } else if asset.percent > 0 {
            percentSpoken = "\(asset.percent) phần trăm"
        } else if asset.amount > 0 {
            percentSpoken = "dưới 1 phần trăm"
        } else {
            percentSpoken = "0 phần trăm"
        }
        var parts = [asset.name, amountSpoken, percentSpoken]
        if let holdingsDetail {
            parts.append(LedgerFormat.spoken(holdingsDetail))
        } else if let automaticDetail {
            parts.append(automaticDetail)
        }
        return parts.joined(separator: ", ")
    }
}
