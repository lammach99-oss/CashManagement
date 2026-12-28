import CashCore
import SwiftData
import SwiftUI

struct WalletCardDetail: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 24

    let asset: AssetSnapshot
    let referenceNow: Date
    let embedsScrollView: Bool
    var bottomRoom: CGFloat = 0
    var canLinkFirstGoldTrade: Bool = false
    let onEditAmount: () -> Void
    let onRefreshPrices: () async -> Void
    let onMissingCard: () -> Void

    @State private var historySnapshots: [NoticeSnapshot] = []
    @State private var monthSummary: PeriodTotals?
    @State private var hasMoreHistory = false
    @State private var pageLimit = 50
    @State private var isLoadingMore = false

    @State private var goldTrades: [GoldTrade] = []
    @State private var goldLedger: GoldLedger?
    @State private var goldUnitValue: HoldingValue?
    @State private var coinPrices: [String: CoinPrice] = [:]
    @State private var goldTradeTarget: GoldTradeFormTarget?
    @State private var errorMessage: String?

    private var priceStore: PriceStore { PriceStore.shared }

    private static let coinsByID: [String: Coin] = Dictionary(
        uniqueKeysWithValues: Coins.all.map { ($0.id, $0) }
    )

    private var holdsGold: Bool {
        asset.usesGoldTrades || asset.holdings.contains { holding in
            if case .gold = holding { return true }
            return false
        }
    }

    private var canTakeEntries: Bool {
        asset.holdings.isEmpty && !asset.usesGoldTrades
    }

    private var canAddGoldTrade: Bool {
        asset.usesGoldTrades || (holdsGold && canLinkFirstGoldTrade)
    }

    private var manualGoldChi: Decimal? {
        guard !asset.usesGoldTrades else { return nil }
        for holding in asset.holdings {
            if case .gold(let chi) = holding, chi > 0 {
                return chi
            }
        }
        return nil
    }

    private var coinHoldings: [(id: String, quantity: Decimal)] {
        asset.holdings.compactMap { holding in
            guard case .coin(let id, let quantity) = holding else { return nil }
            return (id, quantity)
        }
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        Group {
            if embedsScrollView {
                ScrollView {
                    detailContent
                }
                .environment(\.isScrollEnabled, true)
                .refreshable {
                    await onRefreshPrices()
                }
            } else {
                detailContent
            }
        }
        .sheet(item: $goldTradeTarget) { target in
            GoldTradeFormSheet(
                target: target,
                hasExistingTrades: !goldTrades.isEmpty,
                typedCardChi: manualGoldChi
            )
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        // The wallet supplies the new snapshot and time together after each refresh.
        .onChange(of: referenceNow, initial: true) { reload(resetPage: false) }
        .onChange(of: asset.id) { reload(resetPage: true) }
    }

    private var detailContent: some View {
        let calendar = LedgerFormat.calendar
        let showsGoldTrades = asset.usesGoldTrades && !goldTrades.isEmpty
        let showsTransactions = !historySnapshots.isEmpty
        let showsMonthSummary = canTakeEntries || showsTransactions || hasMonthActivity

        return LazyVStack(alignment: .leading, spacing: 0) {
            actionButtons
                .padding(.horizontal, 16)

            if canTakeEntries {
                CardScreenshotButton(card: .wallet(asset.id))
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
            }

            if let holdingsLines = holdingsDetailLines(calendar: calendar), !holdingsLines.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(holdingsLines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(LedgerFormat.spoken(line))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }

            AssetPerformanceSection(asset: asset, referenceNow: referenceNow, onRefreshPrices: onRefreshPrices)
                .id(AssetPerformanceSection.Anchor(id: asset.id))
                .padding(.horizontal, 20)
                .padding(.top, canTakeEntries && asset.holdings.isEmpty ? 8 : 18)

            if showsGoldTrades {
                goldTradesSection
                    .padding(.top, 18)
            }

            if showsMonthSummary, let summary = monthSummary {
                CardMonthTotalsSection(
                    monthNumber: calendar.component(.month, from: referenceNow),
                    summary: summary
                )
                .padding(.horizontal, 20)
                .padding(.top, 18)

                if let footer = LedgerFormat.exclusionFooter(
                    reviewCount: summary.reviewCount,
                    duplicateCount: summary.duplicateCount
                ) {
                    Text(verbatim: footer)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                }
            }

            if showsTransactions {
                transactionsSection(calendar: calendar)
                    .padding(.top, showsMonthSummary ? 8 : 18)
            }

            if !showsGoldTrades && !showsTransactions {
                Text("Chưa có giao dịch nào dùng thẻ này.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.top, 28)
            }
        }
        .padding(.bottom, 24 + bottomRoom)
    }

    private var hasMonthActivity: Bool {
        guard let summary = monthSummary else { return false }
        return summary.hasCountedItems
            || summary.reviewCount > 0 || summary.duplicateCount > 0
    }

    private var actionButtons: some View {
        Group {
            if canAddGoldTrade {
                SecondaryButtonPair(
                    leading: .init(
                        title: "Sửa số vàng",
                        symbol: "pencil",
                        action: onEditAmount
                    ),
                    trailing: .init(
                        title: "Thêm mua bán",
                        symbol: "plus",
                        action: {
                            goldTradeTarget = GoldTradeFormTarget(mode: .new)
                        }
                    )
                )
            } else if canTakeEntries {
                SecondaryButtonPair(
                    leading: .init(
                        title: "Sửa số tiền",
                        symbol: "pencil",
                        action: onEditAmount
                    ),
                    trailing: .init(
                        title: "Nhập giao dịch",
                        symbol: "plus",
                        action: {
                            QuickEntryRouter.shared.openNew(cardID: asset.id)
                        }
                    )
                )
            } else {
                SecondaryActionButton(
                    item: .init(
                        title: coinHoldings.isEmpty ? "Sửa số tiền" : "Sửa số lượng",
                        symbol: "pencil",
                        action: onEditAmount
                    )
                )
            }
        }
    }

    private func holdingsDetailLines(calendar: Calendar) -> [String]? {
        if holdsGold {
            var lines: [String] = []
            if asset.usesGoldTrades && !asset.goldPositions.isEmpty {
                for position in asset.goldPositions {
                    let kindName = LedgerFormat.goldKindName(position.kind)
                    let qty = LedgerFormat.displayQuantity(position.chi, unit: "chỉ")
                    if let quote = position.quote {
                        let buyPerChi = LedgerFormat.displayAmount(quote.price.buy / 10)
                        if let source = LedgerFormat.goldPriceSource(position, now: referenceNow) {
                            lines.append("\(kindName), \(qty), mua vào \(buyPerChi)/chỉ")
                            lines.append(source)
                        } else {
                            let dateTag = LedgerFormat.priceDateTag(
                                quote.price.day,
                                now: referenceNow,
                                calendar: calendar
                            )
                            lines.append("\(kindName), \(qty), mua vào \(buyPerChi)/chỉ, \(dateTag.lowercased())")
                        }
                    } else {
                        lines.append("\(kindName), \(qty)")
                    }
                }
            } else if let chi = manualGoldChi {
                let qty = LedgerFormat.displayQuantity(chi, unit: "chỉ")
                if let pricePerChi = goldUnitValue?.amount {
                    let kind = goldUnitValue?.goldKind ?? asset.goldKind ?? .sjc
                    let priceLine = LedgerFormat.goldBuyPerChiLine(kind: kind, pricePerChi: pricePerChi, masked: true)
                    if let priceDate = goldUnitValue?.priceDate ?? asset.priceDate {
                        let dateTag = LedgerFormat.priceDateTag(priceDate, now: referenceNow, calendar: calendar)
                        lines.append("\(qty), \(priceLine), \(dateTag.lowercased())")
                    } else {
                        lines.append("\(qty), \(priceLine)")
                    }
                } else {
                    lines.append(qty)
                }
            }
            return lines.isEmpty ? nil : lines
        }

        if !coinHoldings.isEmpty {
            var lines: [String] = []
            for holding in coinHoldings {
                let coin = Self.coinsByID[holding.id]
                let symbol = coin?.symbol ?? holding.id.uppercased()
                let qty = LedgerFormat.displayQuantity(holding.quantity, unit: symbol)
                if let quote = coinPrices[holding.id] {
                    let unitText = formattedCoinUnitPrice(quote.vnd)
                    let dateTag = LedgerFormat.priceDateTag(quote.date, now: referenceNow, calendar: calendar)
                    lines.append("\(qty), \(unitText)/\(symbol), \(dateTag.lowercased())")
                } else {
                    lines.append(qty)
                }
            }
            return lines.isEmpty ? nil : lines
        }

        return nil
    }

    private func formattedCoinUnitPrice(_ value: Decimal) -> String {
        if LedgerFormat.hidesAmounts {
            return LedgerFormat.maskedAmount
        }
        if value >= 1 {
            var rounded = Decimal.zero
            var input = value
            NSDecimalRound(&rounded, &input, 0, .plain)
            let whole = NSDecimalNumber(decimal: rounded).int64Value
            return LedgerFormat.unsignedAmount(whole)
        }
        return "\(Quantity.text(value))\u{00A0}₫"
    }

    private var goldTradesSection: some View {
        let vietnamCalendar = Prices.calendar
        let grouped = groupedGoldTrades(calendar: vietnamCalendar)
        let realisedByTrade = goldLedger?.realisedByTrade ?? [:]

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(grouped, id: \.day) { group in
                let headerTitle = LedgerFormat.dayMonthYear(group.day, calendar: vietnamCalendar)
                Text(verbatim: headerTitle)
                    .font(AppFont.sectionHeading)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)

                ForEach(Array(group.trades.enumerated()), id: \.element.id) { index, trade in
                    Button {
                        goldTradeTarget = GoldTradeFormTarget(mode: .edit(trade))
                    } label: {
                        CardGoldTradeRow(
                            trade: trade,
                            realisedProfit: trade.isBuy ? nil : realisedByTrade[trade.id],
                            calendar: vietnamCalendar
                        )
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < group.trades.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 20 : 20 + badgeSize + 12)
                            .padding(.trailing, 20)
                    }
                }
            }
        }
    }

    private func transactionsSection(calendar: Calendar) -> some View {
        let grouped = groupedTransactions(calendar: calendar)

        return VStack(alignment: .leading, spacing: 0) {
            ForEach(grouped, id: \.day) { group in
                let headerTitle = LedgerFormat.dayHeader(group.day, now: referenceNow, calendar: calendar)
                Text(verbatim: headerTitle)
                    .font(AppFont.sectionHeading)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)

                ForEach(Array(group.snapshots.enumerated()), id: \.element.id) { index, snapshot in
                    NavigationLink(value: WalletRoute.transaction(snapshot)) {
                        HStack(spacing: 8) {
                            TransactionRow(snapshot: snapshot, calendar: calendar)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < group.snapshots.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 20 : 20 + badgeSize + 12)
                            .padding(.trailing, 20)
                    }
                }
            }

            if hasMoreHistory {
                Button {
                    loadNextPage()
                } label: {
                    Text("Xem thêm")
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .onAppear {
                    Task { @MainActor in
                        loadNextPage()
                    }
                }
            }
        }
    }

    private func groupedTransactions(calendar: Calendar) -> [(day: Date, snapshots: [NoticeSnapshot])] {
        var result: [(day: Date, snapshots: [NoticeSnapshot])] = []
        for snapshot in historySnapshots {
            let day = calendar.startOfDay(for: snapshot.receivedAt)
            if let lastIndex = result.indices.last, result[lastIndex].day == day {
                result[lastIndex].snapshots.append(snapshot)
            } else {
                result.append((day: day, snapshots: [snapshot]))
            }
        }
        return result
    }

    private func groupedGoldTrades(calendar: Calendar) -> [(day: Date, trades: [GoldTrade])] {
        var result: [(day: Date, trades: [GoldTrade])] = []
        for trade in goldTrades {
            let day = calendar.startOfDay(for: trade.date)
            if let lastIndex = result.indices.last, result[lastIndex].day == day {
                result[lastIndex].trades.append(trade)
            } else {
                result.append((day: day, trades: [trade]))
            }
        }
        return result
    }

    @MainActor
    private func loadNextPage() {
        guard hasMoreHistory, !isLoadingMore else { return }
        isLoadingMore = true
        pageLimit += 50
        reload(resetPage: false)
        isLoadingMore = false
    }

    @MainActor
    private func reload(resetPage: Bool) {
        if resetPage {
            pageLimit = 50
        }
        let calendar = LedgerFormat.calendar
        do {
            let loaded = try CardHistory.load(
                asset.id,
                limit: pageLimit,
                now: referenceNow,
                calendar: calendar,
                in: context
            )
            historySnapshots = loaded.entries.map(NoticeSnapshot.init)
            hasMoreHistory = loaded.hasMore
            monthSummary = loaded.month
        } catch AssetError.missing {
            onMissingCard()
            return
        } catch {
            errorMessage = error.localizedDescription
        }

        if asset.usesGoldTrades {
            do {
                goldTrades = try GoldTradeStore.trades(in: context)
                goldLedger = goldTrades.isEmpty ? nil : try GoldTradeStore.ledger(in: context)
            } catch {
                goldTrades = []
                goldLedger = nil
                errorMessage = error.localizedDescription
            }
            goldUnitValue = nil
        } else {
            goldTrades = []
            goldLedger = nil
            if holdsGold {
                goldUnitValue = try? priceStore.value(of: [.gold(chi: Decimal(1))], in: context)
            } else {
                goldUnitValue = nil
            }
        }

        if !coinHoldings.isEmpty {
            var map: [String: CoinPrice] = [:]
            if let stored = try? context.fetch(FetchDescriptor<StoredCoinPrice>()) {
                for row in stored {
                    if let quote = row.quote {
                        map[row.coinID] = quote
                    }
                }
            }
            coinPrices = map
        } else {
            coinPrices = [:]
        }
    }
}

private struct CardMonthTotalsSection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let monthNumber: Int
    let summary: PeriodTotals

    private var incomingText: String {
        LedgerFormat.displayPlainAmount(summary.incoming)
    }

    private var outgoingText: String {
        LedgerFormat.displayPlainAmount(summary.outgoing)
    }

    private var incomingColor: Color {
        summary.incoming > 0 ? LedgerColors.moneyIn : LedgerColors.secondaryText
    }

    private var outgoingColor: Color {
        summary.outgoing > 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Tháng \(monthNumber)")
                .font(AppFont.strong)
                .foregroundStyle(.primary)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    accessibilityRow(label: "Thu nhập", value: incomingText, color: incomingColor)
                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(height: 0.5)
                    accessibilityRow(label: "Chi tiêu", value: outgoingText, color: outgoingColor)
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    column(label: "Thu nhập", value: incomingText, color: incomingColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 12)

                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(width: 0.5)

                    column(label: "Chi tiêu", value: outgoingText, color: outgoingColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 16)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken(
            "Tháng \(monthNumber), thu nhập \(LedgerFormat.displayAmount(summary.incoming)), chi tiêu \(LedgerFormat.displayAmount(summary.outgoing))."
        ))
    }

    private func column(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .lineLimit(1)
            Text(verbatim: value)
                .font(AppFont.heading)
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
        }
    }

    private func accessibilityRow(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: value)
                .font(AppFont.heading)
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GoldTradeRowFormat {
    let trade: GoldTrade

    var priceText: String {
        if LedgerFormat.hidesAmounts { return LedgerFormat.maskedAmount }
        return "\(LedgerFormat.displayPlainAmount(trade.pricePerChi))/chỉ"
    }

    var amountColor: Color { trade.isBuy ? LedgerColors.moneyOut : LedgerColors.moneyIn }

    var amountText: String {
        guard let total = try? GoldTrades.roundedTotal(chi: trade.chi, pricePerChi: trade.pricePerChi) else {
            return "\u{2013}"
        }
        return LedgerFormat.signedPlainAmount(total, direction: trade.isBuy ? .outgoing : .incoming)
    }
}

private struct CardGoldTradeRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 24

    let trade: GoldTrade
    let realisedProfit: Int64?
    let calendar: Calendar

    private var titleText: String {
        let action = trade.isBuy ? "Mua" : "Bán"
        return "\(action) \(LedgerFormat.displayQuantity(trade.chi)) chỉ \(LedgerFormat.goldKindName(trade.kind))"
    }

    private var format: GoldTradeRowFormat { GoldTradeRowFormat(trade: trade) }

    private var subtitleText: String {
        let pricePart = format.priceText
        let trimmedNote = trade.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedNote.isEmpty {
            return pricePart
        }
        return "\(pricePart), \(LedgerFormat.displayNote(trimmedNote))"
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 12) {
                        leadingIcon
                        textColumn
                    }
                    trailingColumn(alignment: .leading)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    leadingIcon
                    textColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailingColumn(alignment: .trailing)
                        .layoutPriority(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
        .accessibilityHint("Chạm để sửa giao dịch vàng")
    }

    private var leadingIcon: some View {
        CategoryIcon(
            categoryID: nil,
            symbol: "arrow.up.arrow.down",
            placement: .none,
            size: badgeSize
        )
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: titleText)
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            Text(verbatim: subtitleText)
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
        }
    }

    private func trailingColumn(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            AmountText(value: format.amountText)
                .font(AppFont.strong)
                .foregroundStyle(format.amountColor)

            if let profit = realisedProfit {
                let profitColor: Color = profit > 0
                    ? LedgerColors.moneyIn
                    : (profit < 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                AmountText(value: LedgerFormat.netPlainAmount(profit, showPlus: true))
                    .font(AppFont.label)
                    .foregroundStyle(profitColor)
            }
        }
    }

    private var voiceOverLabel: String {
        var parts = [
            titleText,
            "ngày \(LedgerFormat.dayMonthYear(trade.date, calendar: calendar))",
            "đơn giá \(LedgerFormat.displayAmount(trade.pricePerChi)) mỗi chỉ",
            "tổng \(format.amountText)"
        ]
        if let profit = realisedProfit {
            let label = profit >= 0 ? "lãi chốt" : "lỗ chốt"
            parts.append("\(label) \(LedgerFormat.netAmount(profit))")
        }
        let trimmedNote = trade.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
            parts.append(LedgerFormat.displayNote(trimmedNote))
        }
        return LedgerFormat.spoken(parts.joined(separator: ", ") + ".")
    }
}
