import CashCore
import SwiftData
import SwiftUI

struct GoldTradesRoute: Hashable {
    let autoOpenForm: Bool

    init(autoOpenForm: Bool = false) {
        self.autoOpenForm = autoOpenForm
    }
}

struct GoldTradeFormTarget: Identifiable {
    enum Mode {
        case new
        case edit(GoldTrade)
    }

    let id = UUID()
    let mode: Mode
}

struct GoldTradesView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let autoOpenNewForm: Bool

    @State private var trades: [GoldTrade] = []
    @State private var ledger: GoldLedger?
    @State private var typedCardChi: Decimal?
    @State private var formTarget: GoldTradeFormTarget?
    @State private var pendingDeletion: GoldTrade?
    @State private var errorMessage: String?
    @State private var didAutoOpenForm = false

    private var priceStore: PriceStore { PriceStore.shared }

    init(autoOpenNewForm: Bool = false) {
        self.autoOpenNewForm = autoOpenNewForm
    }

    private var hasDeletion: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        Group {
            if trades.isEmpty {
                emptyStateView
            } else {
                tradesList
            }
        }
        .navigationTitle("Sổ vàng")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    formTarget = GoldTradeFormTarget(mode: .new)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Thêm giao dịch vàng")
            }
        }
        .sheet(item: $formTarget) { target in
            GoldTradeFormSheet(
                target: target,
                hasExistingTrades: !trades.isEmpty,
                typedCardChi: typedCardChi,
                onSaved: { reload() }
            )
        }
        .confirmationDialog(
            "Xóa giao dịch vàng này?",
            isPresented: hasDeletion,
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { target in
            Button("Xóa giao dịch", role: .destructive) {
                deleteTrade(target)
            }
            Button("Hủy", role: .cancel) {}
        } message: { _ in
            Text(SheetSync.shared.status != .disconnected
                 ? "Giao dịch này sẽ bị xóa khỏi iPhone và cập nhật trong Google Sheet."
                 : "Giao dịch này sẽ bị xóa khỏi iPhone.")
        }
        .alert("Không thể thực hiện", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            reload()
            if autoOpenNewForm && !didAutoOpenForm {
                didAutoOpenForm = true
                Task { @MainActor in
                    formTarget = GoldTradeFormTarget(mode: .new)
                }
            }
        }
        .task {
            await priceStore.refresh(force: false)
            reload()
        }
        .onChange(of: priceStore.isRefreshing) { _, refreshing in
            if !refreshing {
                reload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AssetStore.didChange)) { _ in
            reload()
        }
    }

    private var emptyStateView: some View {
        ScrollView {
            VStack(spacing: 14) {
                Image(systemName: "book.closed")
                    .font(AppFont.hero)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text("Chưa có giao dịch vàng.")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Vàng đang có sẵn thì nhập như một lần mua.")
                    .font(AppFont.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    formTarget = GoldTradeFormTarget(mode: .new)
                } label: {
                    Text("Thêm giao dịch vàng")
                        .font(AppFont.strong)
                        .foregroundStyle(LedgerColors.onAccent)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(
                            LedgerColors.action,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 44)
            .background(
                LedgerColors.surface,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .padding(.horizontal, 16)
            .padding(.top, 16)
        }
        .background(LedgerColors.canvas.ignoresSafeArea())
    }

    private var tradesList: some View {
        let positions = ledger?.positions ?? []
        let realised = ledger?.realised ?? 0
        let realisedByTrade = ledger?.realisedByTrade ?? [:]
        let unrealised = ledger?.unrealised
        let totalChi = positions.reduce(Decimal.zero) { $0 + $1.chi }
        let calendar = LedgerFormat.vietnamCalendar

        return List {
            Section {
                GoldTradesPocketCard(
                    unrealised: unrealised,
                    realised: realised,
                    totalChi: totalChi
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if !positions.isEmpty {
                Section {
                    ForEach(positions, id: \.kind) { position in
                        GoldPositionRow(position: position)
                    }
                } header: {
                    Text("Đang giữ")
                        .font(AppFont.labelStrong)
                        .textCase(nil)
                }
                .listRowBackground(LedgerColors.surface)
            }

            Section {
                ForEach(trades) { trade in
                    Button {
                        formTarget = GoldTradeFormTarget(mode: .edit(trade))
                    } label: {
                        GoldTradeListRow(
                            trade: trade,
                            realisedProfit: trade.isBuy ? nil : realisedByTrade[trade.id],
                            calendar: calendar
                        )
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Xóa") {
                            pendingDeletion = trade
                        }
                        .tint(LedgerColors.destructive)
                    }
                }
            } header: {
                Text("Giao dịch")
                    .font(AppFont.labelStrong)
                    .textCase(nil)
            } footer: {
                Text("Lãi tạm tính dùng giá tiệm mua vào, nên vàng vừa mua thường hiện lỗ.")
                    .font(AppFont.label)
            }
            .listRowBackground(LedgerColors.surface)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .refreshable {
            await priceStore.refresh(force: true)
            reload()
        }
    }

    @MainActor
    private func reload() {
        do {
            trades = try GoldTradeStore.trades(in: context)
            ledger = try GoldTradeStore.ledger(in: context)
            typedCardChi = Self.findTypedGoldChi(in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteTrade(_ trade: GoldTrade) {
        do {
            try GoldTradeStore.delete(id: trade.id, in: context)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private static func findTypedGoldChi(in context: ModelContext) -> Decimal? {
        guard let assets = try? AssetStore.load(in: context) else { return nil }
        for asset in assets where !asset.usesGoldTrades {
            for holding in asset.holdings {
                if case .gold(let chi) = holding, chi > 0 {
                    return chi
                }
            }
        }
        return nil
    }
}

private struct GoldTradesPocketCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let unrealised: Int64?
    let realised: Int64
    let totalChi: Decimal

    private var unrealisedText: String {
        guard let unrealised else { return "\u{2013}" }
        return LedgerFormat.netAmount(unrealised)
    }

    private var unrealisedColor: Color {
        guard let unrealised else { return LedgerColors.pocketSecondary }
        if unrealised > 0 { return LedgerColors.pocketMoneyIn }
        if unrealised < 0 { return LedgerColors.pocketMoneyOut }
        return LedgerColors.onPocket
    }

    private var realisedColor: Color {
        if realised > 0 { return LedgerColors.pocketMoneyIn }
        if realised < 0 { return LedgerColors.pocketMoneyOut }
        return LedgerColors.pocketSecondary
    }

    var body: some View {
        PocketContainer(showsShadow: false, horizontalPadding: 20, verticalPadding: 22) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lãi tạm tính")
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.pocketSecondary)

                    AmountText(value: unrealisedText)
                        .font(AppFont.hero)
                        .foregroundStyle(unrealisedColor)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: unrealisedText)
                }
                .accessibilityElement(children: .combine)

                secondaryFigures
                    .padding(.top, 18)
            }
        }
    }

    @ViewBuilder
    private var secondaryFigures: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                realisedColumn
                holdingColumn
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    realisedColumn
                    Spacer(minLength: 12)
                    holdingColumn
                }
                VStack(alignment: .leading, spacing: 12) {
                    realisedColumn
                    holdingColumn
                }
            }
        }
    }

    private var realisedColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Lãi đã chốt")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.netAmount(realised))
                .font(AppFont.strong)
                .foregroundStyle(realisedColor)
        }
        .accessibilityElement(children: .combine)
    }

    private var holdingColumn: some View {
        let holdingText = LedgerFormat.displayQuantity(totalChi, unit: "chỉ")
        return VStack(alignment: .leading, spacing: 4) {
            Text("Số vàng đang giữ")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            Text(verbatim: holdingText)
                .font(AppFont.strong)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onPocket)
                .accessibilityLabel(LedgerFormat.spoken(holdingText))
        }
        .accessibilityElement(children: .combine)
    }
}

private struct GoldPositionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let position: GoldPosition

    private var unrealisedText: String {
        guard let unrealised = position.unrealised else { return "\u{2013}" }
        return LedgerFormat.netAmount(unrealised)
    }

    private var unrealisedColor: Color {
        guard let unrealised = position.unrealised else { return .secondary }
        if unrealised > 0 { return LedgerColors.moneyIn }
        if unrealised < 0 { return LedgerColors.moneyOut }
        return .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: LedgerFormat.goldKindName(position.kind))
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                let chiText = LedgerFormat.displayQuantity(position.chi, unit: "chỉ")
                Text(verbatim: chiText)
                    .font(AppFont.strong)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .accessibilityLabel(LedgerFormat.spoken(chiText))
            }

            metricRow(
                label: "Giá vốn bình quân",
                value: LedgerFormat.hidesAmounts
                    ? LedgerFormat.maskedAmount
                    : "\(LedgerFormat.displayAmount(position.averagePerChi))/chỉ",
                color: .primary
            )

            metricRow(
                label: "Giá trị hiện tại",
                value: position.value.map(LedgerFormat.displayAmount) ?? "Chưa có giá",
                color: position.value == nil ? .secondary : .primary
            )

            if let source = LedgerFormat.goldPriceSource(position, now: Date()) {
                Text(verbatim: source)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }

            metricRow(
                label: "Lãi tạm tính",
                value: unrealisedText,
                color: unrealisedColor
            )
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func metricRow(label: String, value: String, color: Color) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                AmountText(value: value)
                    .font(AppFont.tableStrong)
                    .foregroundStyle(color)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                AmountText(value: value)
                    .font(AppFont.tableStrong)
                    .foregroundStyle(color)
            }
        }
    }
}

private struct GoldTradeListRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let trade: GoldTrade
    let realisedProfit: Int64?
    let calendar: Calendar

    private var titleText: String {
        let action = trade.isBuy ? "Mua" : "Bán"
        return "\(action) \(LedgerFormat.displayQuantity(trade.chi)) chỉ \(LedgerFormat.goldKindName(trade.kind))"
    }

    private var totalText: String {
        if let total = try? GoldTrades.roundedTotal(chi: trade.chi, pricePerChi: trade.pricePerChi) {
            return LedgerFormat.displayAmount(total)
        }
        return "\u{2013}"
    }

    private var subtitleText: String {
        let dateText = LedgerFormat.dayMonthYear(trade.date, calendar: calendar)
        if LedgerFormat.hidesAmounts {
            return "\(dateText) · \(LedgerFormat.maskedAmount)"
        }
        return "\(dateText) · \(LedgerFormat.displayAmount(trade.pricePerChi))/chỉ"
    }

    private var trimmedNote: String? {
        let trimmed = trade.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    leftColumn
                    rightColumn(alignment: .leading)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    leftColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                    rightColumn(alignment: .trailing)
                        .layoutPriority(1)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
        .accessibilityHint("Chạm để sửa giao dịch")
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: titleText)
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: subtitleText)
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let trimmedNote {
                Text(verbatim: trimmedNote)
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func rightColumn(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            AmountText(value: totalText)
                .font(AppFont.strong)
                .foregroundStyle(.primary)

            if let profit = realisedProfit {
                let profitColor: Color = profit > 0
                    ? LedgerColors.moneyIn
                    : (profit < 0 ? LedgerColors.moneyOut : .secondary)
                AmountText(value: LedgerFormat.netAmount(profit))
                    .font(AppFont.labelMedium)
                    .foregroundStyle(profitColor)
            }
        }
    }

    private var voiceOverLabel: String {
        var parts = [
            titleText,
            "ngày \(LedgerFormat.dayMonthYear(trade.date, calendar: calendar))",
            "đơn giá \(LedgerFormat.displayAmount(trade.pricePerChi)) mỗi chỉ",
            "tổng \(totalText)"
        ]
        if let profit = realisedProfit {
            let label = profit >= 0 ? "lãi chốt" : "lỗ chốt"
            parts.append("\(label) \(LedgerFormat.netAmount(profit))")
        }
        if let trimmedNote {
            parts.append(trimmedNote)
        }
        return LedgerFormat.spoken(parts.joined(separator: ", ") + ".")
    }
}
