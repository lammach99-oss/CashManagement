import CashCore
import Charts
import SwiftData
import SwiftUI

struct GoldHistorySheetTarget: Identifiable {
    let id = UUID()
    let kind: GoldKind
}

struct GoldPriceHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedKind: GoldKind
    @State private var selectedRange: GoldHistoryRange = .month
    @State private var days: [GoldDay] = []
    @State private var selectedDate: Date?

    private var priceStore: PriceStore { PriceStore.shared }

    init(initialKind: GoldKind = .sjc) {
        _selectedKind = State(initialValue: initialKind)
    }

    var body: some View {
        let calendar = LedgerFormat.vietnamCalendar
        let allRows = Self.makeRows(from: days)
        let visibleRows = Self.filterRows(allRows, range: selectedRange, calendar: calendar)
        let newestFirstRows = Array(visibleRows.reversed())

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    WalletSegmentedControl(
                        options: GoldKind.allCases,
                        selection: selectedKind,
                        title: LedgerFormat.goldKindName
                    ) { newKind in
                        guard newKind != selectedKind else { return }
                        selectedKind = newKind
                        selectedDate = nil
                        reload()
                    }

                    if let latestRow = allRows.last {
                        if let error = priceStore.lastError {
                            quietErrorLine(error)
                        }

                        GoldSummaryPocketCard(
                            row: latestRow,
                            calendar: calendar
                        )

                        goldTradesLinkRow

                        WalletSegmentedControl(
                            options: GoldHistoryRange.allCases,
                            selection: selectedRange,
                            title: \.title
                        ) { newRange in
                            guard newRange != selectedRange else { return }
                            selectedRange = newRange
                            selectedDate = nil
                        }

                        GoldHistoryChartCard(
                            days: visibleRows.map(\.day),
                            calendar: calendar,
                            chartKey: "\(selectedKind.rawValue)-\(selectedRange.rawValue)-\(visibleRows.count)",
                            selectedDate: $selectedDate
                        )

                        GoldHistoryTableCard(
                            rows: newestFirstRows,
                            calendar: calendar
                        )

                        Text("Giá tham khảo từ vang.today. Ứng dụng lưu thêm giá mỗi ngày bạn mở app.")
                            .font(AppFont.label)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    } else {
                        goldTradesLinkRow
                        emptyStateView
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .refreshable {
                await refresh(force: true)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Giá vàng trong nước")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: GoldTradesRoute.self) { route in
                GoldTradesView(autoOpenNewForm: route.autoOpenForm)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            reload()
        }
        .task {
            await refresh(force: false)
        }
        .onChange(of: priceStore.isRefreshing) { _, refreshing in
            if !refreshing {
                reload()
            }
        }
        .presentationDetents([.large])
    }

    private var goldTradesLinkRow: some View {
        NavigationLink(value: GoldTradesRoute()) {
            HStack(spacing: 10) {
                Image(systemName: "book.closed")
                    .font(AppFont.strong)
                    .foregroundStyle(LedgerColors.accent)
                    .accessibilityHidden(true)

                Text("Sổ vàng")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                Image(systemName: "chevron.right")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 48)
            .background(
                LedgerColors.surface,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.985, pressedOpacity: 0.92))
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(AppFont.hero)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text("Chưa có giá vàng.")
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let error = priceStore.lastError {
                Text(verbatim: error)
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                Task { @MainActor in
                    await refresh(force: true)
                }
            } label: {
                HStack(spacing: 8) {
                    if priceStore.isRefreshing {
                        ProgressView()
                            .tint(LedgerColors.onAccent)
                    }
                    Text("Thử lại")
                        .font(AppFont.labelStrong)
                }
                .foregroundStyle(LedgerColors.onAccent)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(
                    LedgerColors.action,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
            .disabled(priceStore.isRefreshing)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 44)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    private func quietErrorLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .accessibilityHidden(true)
            Text(verbatim: message)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        }
        .font(AppFont.label)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    @MainActor
    private func reload() {
        days = (try? priceStore.goldHistory(selectedKind, in: context)) ?? []
    }

    @MainActor
    private func refresh(force: Bool) async {
        await priceStore.refresh(force: force)
        reload()
    }

    private static func makeRows(from days: [GoldDay]) -> [GoldHistoryRow] {
        days.enumerated().map { index, day in
            let delta = index > 0 ? day.buy - days[index - 1].buy : nil
            return GoldHistoryRow(day: day, buyDelta: delta)
        }
    }

    private static func filterRows(
        _ rows: [GoldHistoryRow],
        range: GoldHistoryRange,
        calendar: Calendar
    ) -> [GoldHistoryRow] {
        guard let latest = rows.last?.day.day else { return [] }
        switch range {
        case .week:
            guard let start = calendar.date(byAdding: .day, value: -6, to: latest) else { return rows }
            return rows.filter { $0.day.day >= start }
        case .month:
            guard let start = calendar.date(byAdding: .day, value: -29, to: latest) else { return rows }
            return rows.filter { $0.day.day >= start }
        case .all:
            return rows
        }
    }
}

private enum GoldHistoryRange: String, CaseIterable, Hashable {
    case week
    case month
    case all

    var title: String {
        switch self {
        case .week: return "7 ngày"
        case .month: return "30 ngày"
        case .all: return "Tất cả"
        }
    }
}

private struct GoldHistoryRow: Identifiable, Hashable {
    let day: GoldDay
    let buyDelta: Int64?

    var id: Date { day.day }
}

private struct GoldSummaryPocketCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let row: GoldHistoryRow
    let calendar: Calendar

    var body: some View {
        PocketContainer(showsShadow: false, horizontalPadding: 20, verticalPadding: 22) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mua vào · đồng/lượng")
                        .font(AppFont.tableStrong)
                        .foregroundStyle(LedgerColors.pocketSecondary)

                    AmountText(value: LedgerFormat.unsignedAmount(row.day.buy))
                        .font(AppFont.hero)
                        .foregroundStyle(LedgerColors.onPocket)
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: row.day.buy)
                }
                .accessibilityElement(children: .combine)

                secondaryFigures
                    .padding(.top, 18)

                Text(verbatim: "Ngày \(LedgerFormat.dayMonthYear(row.day.day, calendar: calendar))")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.pocketSecondary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }
        }
    }

    @ViewBuilder
    private var secondaryFigures: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                sellColumn
                changeColumn
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    sellColumn
                    Spacer(minLength: 12)
                    changeColumn
                }
                VStack(alignment: .leading, spacing: 12) {
                    sellColumn
                    changeColumn
                }
            }
        }
    }

    private var sellColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Bán ra")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.unsignedAmount(row.day.sell))
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.onPocket)
        }
        .accessibilityElement(children: .combine)
    }

    private var changeColumn: some View {
        let deltaText: String
        let deltaColor: Color
        if let delta = row.buyDelta {
            deltaText = LedgerFormat.netAmount(delta, masked: false)
            if delta > 0 {
                deltaColor = LedgerColors.pocketMoneyIn
            } else if delta < 0 {
                deltaColor = LedgerColors.onPocket
            } else {
                deltaColor = LedgerColors.pocketSecondary
            }
        } else {
            deltaText = "\u{2013}"
            deltaColor = LedgerColors.pocketSecondary
        }

        return VStack(alignment: .leading, spacing: 4) {
            Text("So với ngày trước")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: deltaText)
                .font(AppFont.strong)
                .foregroundStyle(deltaColor)
        }
        .accessibilityElement(children: .combine)
    }
}

private enum GoldChartSeries: String, CaseIterable {
    case buy = "Mua vào"
    case sell = "Bán ra"

    var color: Color {
        switch self {
        case .buy: return LedgerColors.goldBuy
        case .sell: return LedgerColors.goldSell
        }
    }
}

private struct GoldHistoryChartCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let days: [GoldDay]
    let calendar: Calendar
    let chartKey: String
    @Binding var selectedDate: Date?

    private var selectedDay: GoldDay? {
        guard let selectedDate, !days.isEmpty else { return nil }
        return days.min {
            abs($0.day.timeIntervalSince(selectedDate)) < abs($1.day.timeIntervalSince(selectedDate))
        }
    }

    private var yDomain: ClosedRange<Double> {
        guard let minVal = days.map({ min($0.buy, $0.sell) }).min(),
              let maxVal = days.map({ max($0.buy, $0.sell) }).max() else {
            return 0...1
        }
        let span = maxVal - minVal
        let pad: Double
        if span > 0 {
            pad = max(Double(span) * 0.15, 500_000)
        } else {
            pad = max(Double(maxVal) * 0.02, 1_000_000)
        }
        let lower = max(0, Double(minVal) - pad)
        let upper = Double(maxVal) + pad
        return lower...max(upper, lower + 1)
    }

    private var xDomain: ClosedRange<Date> {
        guard let first = days.first?.day, let last = days.last?.day else {
            let now = Date()
            return now...now.addingTimeInterval(86_400)
        }
        if first < last {
            return first...last
        }
        return first.addingTimeInterval(-43_200)...first.addingTimeInterval(43_200)
    }

    private var xAxisDates: [Date] {
        guard !days.isEmpty else { return [] }
        let desired = dynamicTypeSize.isAccessibilitySize ? 3 : 4
        if days.count <= desired {
            return days.map(\.day)
        }
        var indices: [Int] = []
        let lastIndex = days.count - 1
        for step in 0..<desired {
            let index = Int((Double(step) * Double(lastIndex) / Double(desired - 1)).rounded())
            if indices.last != index {
                indices.append(index)
            }
        }
        return indices.map { days[$0].day }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            legendHeader

            Chart {
                ForEach(days, id: \.day) { day in
                    LineMark(
                        x: .value("Ngày", day.day),
                        y: .value("Giá", Double(day.sell)),
                        series: .value("Loại", GoldChartSeries.sell.rawValue)
                    )
                    .foregroundStyle(LedgerColors.goldSell)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                ForEach(days, id: \.day) { day in
                    LineMark(
                        x: .value("Ngày", day.day),
                        y: .value("Giá", Double(day.buy)),
                        series: .value("Loại", GoldChartSeries.buy.rawValue)
                    )
                    .foregroundStyle(LedgerColors.goldBuy)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                if days.count == 1, let only = days.first {
                    PointMark(
                        x: .value("Ngày", only.day),
                        y: .value("Giá", Double(only.sell))
                    )
                    .foregroundStyle(LedgerColors.goldSell)
                    .symbolSize(48)

                    PointMark(
                        x: .value("Ngày", only.day),
                        y: .value("Giá", Double(only.buy))
                    )
                    .foregroundStyle(LedgerColors.goldBuy)
                    .symbolSize(48)
                }

                if let selectedDay {
                    RuleMark(x: .value("Ngày", selectedDay.day))
                        .foregroundStyle(Color.primary.opacity(0.25))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    PointMark(
                        x: .value("Ngày", selectedDay.day),
                        y: .value("Giá", Double(selectedDay.sell))
                    )
                    .foregroundStyle(LedgerColors.goldSell)
                    .symbolSize(52)

                    PointMark(
                        x: .value("Ngày", selectedDay.day),
                        y: .value("Giá", Double(selectedDay.buy))
                    )
                    .foregroundStyle(LedgerColors.goldBuy)
                    .symbolSize(52)
                }
            }
            .chartLegend(.hidden)
            .chartYScale(domain: yDomain)
            .chartXScale(domain: xDomain)
            .chartXSelection(value: $selectedDate)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.primary.opacity(0.1))
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(verbatim: LedgerFormat.shortAxisAmount(amount, masked: false))
                                .font(AppFont.axis)
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: xAxisDates) { value in
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(verbatim: LedgerFormat.dayMonth(date, calendar: calendar))
                                .font(AppFont.axis)
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                }
            }
            .frame(height: dynamicTypeSize.isAccessibilitySize ? 250 : 210)
            .transaction { $0.animation = nil }
            .id(chartKey)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: chartKey)
            .accessibilityRepresentation {
                VStack {
                    ForEach(days, id: \.day) { day in
                        Text(verbatim: LedgerFormat.goldDayAccessibilityLabel(day, calendar: calendar))
                    }
                }
            }
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(alignment: .top) {
            if let selectedDay {
                GoldChartCallout(day: selectedDay, calendar: calendar)
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .transition(reduceMotion ? .identity : .opacity)
                    .allowsHitTesting(false)
            }
        }
        .sensoryFeedback(.selection, trigger: selectedDay?.day) { _, newValue in
            newValue != nil
        }
    }

    @ViewBuilder
    private var legendHeader: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    legendItems
                    Text("đồng/lượng")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    legendItems
                    Spacer(minLength: 8)
                    Text("đồng/lượng")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .opacity(selectedDay == nil ? 1 : 0)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var legendItems: some View {
        ForEach(GoldChartSeries.allCases, id: \.self) { series in
            HStack(spacing: 6) {
                Capsule()
                    .fill(series.color)
                    .frame(width: 14, height: 3)
                Text(series.rawValue)
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct GoldChartCallout: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let day: GoldDay
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: LedgerFormat.dayMonthYear(day.day, calendar: calendar))
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    calloutItem(series: .buy, amount: day.buy)
                    calloutItem(series: .sell, amount: day.sell)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        calloutItem(series: .buy, amount: day.buy)
                        calloutItem(series: .sell, amount: day.sell)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        calloutItem(series: .buy, amount: day.buy)
                        calloutItem(series: .sell, amount: day.sell)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            LedgerColors.canvas,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }

    private func calloutItem(series: GoldChartSeries, amount: Int64) -> some View {
        HStack(spacing: 6) {
            Capsule()
                .fill(series.color)
                .frame(width: 10, height: 3)
            Text(series.rawValue)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            AmountText(value: LedgerFormat.unsignedAmount(amount))
                .font(AppFont.caption)
                .foregroundStyle(.primary)
        }
    }
}

private struct GoldHistoryTableCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var dateColumnWidth: CGFloat = 48
    @ScaledMetric(relativeTo: .footnote) private var deltaColumnWidth: CGFloat = 76

    let rows: [GoldHistoryRow]
    let calendar: Calendar

    private var spansYears: Bool {
        guard let first = rows.first, let last = rows.last else { return false }
        return !calendar.isDate(first.day.day, equalTo: last.day.day, toGranularity: .year)
    }

    private var useStackedLayout: Bool {
        dynamicTypeSize.isAccessibilitySize || dynamicTypeSize >= .xxxLarge
    }

    var body: some View {
        VStack(spacing: 0) {
            if useStackedLayout {
                HStack {
                    Text("Đơn vị: đồng/lượng")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)
                Divider()
            } else {
                headerRow
                Divider()
            }

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                Group {
                    if useStackedLayout {
                        stackedRow(row)
                    } else {
                        horizontalRow(row)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    LedgerFormat.goldDayAccessibilityLabel(
                        row.day,
                        delta: row.buyDelta,
                        calendar: calendar
                    )
                )

                if index < rows.count - 1 {
                    Divider()
                        .padding(.leading, 16)
                }
            }
        }
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Đơn vị: đồng/lượng")
                .font(AppFont.axis)
                .foregroundStyle(Color(uiColor: .secondaryLabel))

            HStack(spacing: 8) {
                Text("Ngày")
                    .frame(width: dateColumnWidth, alignment: .leading)
                Text("Mua vào")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text("Bán ra")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text("Thay đổi")
                    .frame(width: deltaColumnWidth, alignment: .trailing)
            }
            .font(AppFont.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .accessibilityHidden(true)
    }

    private func horizontalRow(_ row: GoldHistoryRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            let year = spansYears ? "\n\(calendar.component(.year, from: row.day.day))" : ""
            Text(verbatim: LedgerFormat.dayMonth(row.day.day, calendar: calendar) + year)
                .font(AppFont.label)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(spansYears ? 2 : 1)
                .minimumScaleFactor(0.8)
                .frame(width: dateColumnWidth, alignment: .leading)

            Text(verbatim: LedgerFormat.plainAmount(row.day.buy))
                .font(AppFont.caption)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .trailing)

            Text(verbatim: LedgerFormat.plainAmount(row.day.sell))
                .font(AppFont.caption)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .trailing)

            Text(verbatim: LedgerFormat.signedPlainDelta(row.buyDelta))
                .font(AppFont.caption)
                .foregroundStyle(deltaColor(row.buyDelta))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(width: deltaColumnWidth, alignment: .trailing)
        }
    }

    private func stackedRow(_ row: GoldHistoryRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: spansYears ? LedgerFormat.dayMonthYear(row.day.day, calendar: calendar)
                                     : LedgerFormat.dayMonth(row.day.day, calendar: calendar))
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .monospacedDigit()

            VStack(alignment: .leading, spacing: 2) {
                Text("Mua vào")
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                AmountText(value: LedgerFormat.unsignedAmount(row.day.buy))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(.primary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Bán ra")
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                AmountText(value: LedgerFormat.unsignedAmount(row.day.sell))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(.primary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Thay đổi")
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                AmountText(value: LedgerFormat.signedPlainDelta(row.buyDelta))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(deltaColor(row.buyDelta))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func deltaColor(_ delta: Int64?) -> Color {
        guard let delta, delta != 0 else { return .secondary }
        return delta > 0 ? LedgerColors.moneyIn : .primary
    }
}
