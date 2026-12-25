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
                    .symbolVariant(.none)
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityHidden(true)

                Text("Chưa có giao dịch vàng.")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text("Vàng đang có sẵn thì nhập như một lần mua.")
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    formTarget = GoldTradeFormTarget(mode: .new)
                } label: {
                    Text("Thêm giao dịch vàng")
                        .font(AppFont.strong)
                        .foregroundStyle(LedgerColors.onAccent)
                        .padding(.horizontal, 24)
                        .frame(minHeight: 48)
                        .background(
                            LedgerColors.action,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                }
                .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 48)
        }
        .clearsBottomBar()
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
            GoldTradesSummaryHeader(
                unrealised: unrealised,
                realised: realised,
                totalChi: totalChi
            )
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(LedgerColors.canvas)

            if !positions.isEmpty {
                Section {
                    ForEach(positions, id: \.kind) { position in
                        GoldPositionRow(position: position)
                            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                            .listRowSeparatorTint(LedgerColors.separator)
                            .listRowBackground(LedgerColors.canvas)
                    }
                } header: {
                    Text("Đang giữ")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }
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
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }
            } header: {
                Text("Giao dịch")
                    .font(AppFont.sectionHeading)
                    .foregroundStyle(.primary)
                    .textCase(nil)
            } footer: {
                Text("Lãi tạm tính dùng giá tiệm mua vào, nên vàng vừa mua thường hiện lỗ.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .clearsBottomBar()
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

private struct GoldTradesSummaryHeader: View {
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
        guard let unrealised else { return LedgerColors.secondaryText }
        if unrealised > 0 { return LedgerColors.moneyIn }
        if unrealised < 0 { return LedgerColors.moneyOut }
        return .primary
    }

    private var realisedColor: Color {
        if realised > 0 { return LedgerColors.moneyIn }
        if realised < 0 { return LedgerColors.moneyOut }
        return LedgerColors.secondaryText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Lãi tạm tính")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)

                AmountText(value: unrealisedText, smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(unrealisedColor)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: unrealisedText)
            }
            .accessibilityElement(children: .combine)

            VStack(spacing: 0) {
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        realisedColumn
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                        holdingColumn
                    }
                    .padding(.vertical, 10)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        realisedColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 12)

                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(width: 0.5)

                        holdingColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 16)
                    }
                    .padding(.vertical, 10)
                }

                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)
            }
        }
    }

    private var realisedColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Lãi đã chốt")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: LedgerFormat.netPlainAmount(realised, showPlus: true))
                .font(AppFont.heading)
                .foregroundStyle(realisedColor)
        }
        .accessibilityElement(children: .combine)
    }

    private var holdingColumn: some View {
        let holdingText = LedgerFormat.displayQuantity(totalChi, unit: "chỉ")
        return VStack(alignment: .leading, spacing: 4) {
            Text("Số vàng đang giữ")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            Text(verbatim: holdingText)
                .font(AppFont.heading)
                .monospacedDigit()
                .foregroundStyle(.primary)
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
        return LedgerFormat.netPlainAmount(unrealised, showPlus: true)
    }

    private var unrealisedColor: Color {
        guard let unrealised = position.unrealised else { return LedgerColors.secondaryText }
        if unrealised > 0 { return LedgerColors.moneyIn }
        if unrealised < 0 { return LedgerColors.moneyOut }
        return LedgerColors.secondaryText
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
                    : "\(LedgerFormat.displayPlainAmount(position.averagePerChi))/chỉ",
                color: .primary
            )

            metricRow(
                label: "Giá trị hiện tại",
                value: position.value.map(LedgerFormat.displayPlainAmount) ?? "Chưa có giá",
                color: position.value == nil ? LedgerColors.secondaryText : .primary
            )

            if let source = LedgerFormat.goldPriceSource(position, now: Date()) {
                Text(verbatim: source)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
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
                    .foregroundStyle(LedgerColors.secondaryText)
                AmountText(value: value)
                    .font(AppFont.tableStrong)
                    .foregroundStyle(color)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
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
            return LedgerFormat.displayPlainAmount(total)
        }
        return "\u{2013}"
    }

    private var subtitleText: String {
        let dateText = LedgerFormat.dayMonthYear(trade.date, calendar: calendar)
        if LedgerFormat.hidesAmounts {
            return "\(dateText), \(LedgerFormat.maskedAmount)"
        }
        return "\(dateText), \(LedgerFormat.displayPlainAmount(trade.pricePerChi))/chỉ"
    }

    private var trimmedNote: String? {
        let trimmed = trade.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : LedgerFormat.displayNote(trimmed)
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
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
        .accessibilityHint("Chạm để sửa giao dịch")
    }

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: titleText)
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: subtitleText)
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if let trimmedNote {
                Text(verbatim: trimmedNote)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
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
                    : (profit < 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                AmountText(value: LedgerFormat.netPlainAmount(profit, showPlus: true))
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
