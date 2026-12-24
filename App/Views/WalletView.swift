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

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            walletScroll
                .background(LedgerColors.canvas.ignoresSafeArea())
                .navigationTitle("Tài sản")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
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

    private var walletScroll: some View {
        let calendar = LedgerFormat.calendar
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                summaryHeader

                if let priceError = priceStore.lastError {
                    priceErrorRow(priceError)
                        .padding(.top, 10)
                }

                cardsSection(calendar: calendar)
                    .padding(.top, 20)

                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)
                    .padding(.top, 20)

                bottomActions
                    .padding(.top, 8)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .refreshable {
            await refreshPrices(force: true)
        }
    }

    private var summaryHeader: some View {
        let outgoing = monthSummary?.outgoing ?? 0
        let incoming = monthSummary?.incoming ?? 0
        let totalText = LedgerFormat.displayAmount(totalAmount)

        return VStack(alignment: .leading, spacing: 6) {
            AmountText(value: totalText, smallerCurrency: true)
                .font(AppFont.hero)
                .foregroundStyle(.primary)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: totalAmount)
                .accessibilityLabel("Tổng tài sản, \(LedgerFormat.spoken(totalText))")

            if hasAnyEntered {
                let line = "Tháng \(monthNumber) ra \(LedgerFormat.displayPlainAmount(outgoing)), vào \(LedgerFormat.displayPlainAmount(incoming))"
                Text(verbatim: line)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(
                        "Tháng \(monthNumber), tiền ra \(LedgerFormat.displayAmount(outgoing)), tiền vào \(LedgerFormat.displayAmount(incoming))"
                    ))
            } else {
                Text("Chạm vào một thẻ để nhập số tiền.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    @ViewBuilder
    private func cardsSection(calendar: Calendar) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 12) {
                ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                    WalletCardButton(
                        asset: asset,
                        index: index,
                        isStacked: false,
                        referenceNow: referenceNow,
                        calendar: calendar
                    ) {
                        sheetTarget = AmountSheetTarget(asset: asset)
                    }
                    .opacity(hasSettled ? 1 : 0)
                    .offset(y: (hasSettled || reduceMotion) ? 0 : 8)
                    .animation(settleAnimation(for: index), value: hasSettled)
                }
            }
        } else {
            VStack(spacing: -WalletCardButton.skirtHeight) {
                ForEach(Array(assets.enumerated()), id: \.element.id) { index, asset in
                    WalletCardButton(
                        asset: asset,
                        index: index,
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
        }
    }

    @ViewBuilder
    private var bottomActions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                plainActionButton(symbol: "chart.line.uptrend.xyaxis", title: "Giá vàng") {
                    goldHistoryTarget = GoldHistorySheetTarget(kind: .sjc)
                }
                plainActionButton(symbol: "plus", title: "Thêm thẻ") {
                    newAssetName = ""
                    showingAddAlert = true
                }
            }
        } else {
            HStack(spacing: 28) {
                plainActionButton(symbol: "chart.line.uptrend.xyaxis", title: "Giá vàng") {
                    goldHistoryTarget = GoldHistorySheetTarget(kind: .sjc)
                }
                plainActionButton(symbol: "plus", title: "Thêm thẻ") {
                    newAssetName = ""
                    showingAddAlert = true
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func plainActionButton(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .symbolVariant(.none)
                    .font(AppFont.rowTitle)
                    .accessibilityHidden(true)
                Text(title)
                    .font(AppFont.rowTitle)
            }
            .foregroundStyle(.primary)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func settleAnimation(for index: Int) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.2)
        }
        return .easeOut(duration: 0.28).delay(Double(index) * 0.03)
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
    static let cornerRadius: CGFloat = 14
    static let headerMinHeight: CGFloat = 60
    static let skirtHeight: CGFloat = 56

    private static let coinSymbols: [String: String] = Dictionary(
        uniqueKeysWithValues: Coins.all.map { ($0.id, $0.symbol) }
    )

    let asset: AssetSnapshot
    let index: Int
    let isStacked: Bool
    let referenceNow: Date
    let calendar: Calendar
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            cardContent
                .background(LedgerColors.note(asset.colorIndex))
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
        .buttonStyle(TactilePressStyle(pressedScale: 0.985, pressedOpacity: 0.95))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
    }

    @ViewBuilder
    private var cardContent: some View {
        if isStacked {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: asset.name)
                            .font(AppFont.strong)
                            .foregroundStyle(LedgerColors.onNote)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        trailingAmount
                            .layoutPriority(1)
                    }

                    if let subtitle {
                        Text(verbatim: subtitle)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .frame(minHeight: Self.headerMinHeight, alignment: .topLeading)

                Color.clear
                    .frame(height: Self.skirtHeight)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: asset.name)
                    .font(AppFont.strong)
                    .foregroundStyle(LedgerColors.onNote)
                    .fixedSize(horizontal: false, vertical: true)

                trailingAmount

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
            return "tự cập nhật"
        }
        if calendar.isDate(updatedAt, inSameDayAs: referenceNow) {
            return "tự cập nhật lúc \(LedgerFormat.time(updatedAt, calendar: calendar))"
        }
        return "tự cập nhật \(LedgerFormat.dayMonth(updatedAt, calendar: calendar))"
    }

    private var subtitle: String? {
        var parts: [String] = []
        if asset.updatedAt != nil {
            if asset.percent > 0 {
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
        if asset.percent > 0 {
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
