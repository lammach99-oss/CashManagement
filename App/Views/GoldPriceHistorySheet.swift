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
                VStack(alignment: .leading, spacing: 20) {
                    Picker("Loại vàng", selection: $selectedKind) {
                        ForEach(GoldKind.allCases, id: \.self) { kind in
                            Text(LedgerFormat.goldKindName(kind)).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: selectedKind) { _, _ in
                        selectedDate = nil
                        reload()
                    }

                    if let latestRow = allRows.last {
                        if let error = priceStore.lastError {
                            quietErrorLine(error)
                        }

                        GoldSummarySection(
                            row: latestRow,
                            calendar: calendar
                        )

                        goldTradesLinkRow

                        Picker("Khoảng thời gian", selection: $selectedRange) {
                            ForEach(GoldHistoryRange.allCases, id: \.self) { range in
                                Text(range.title).tag(range)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: selectedRange) { _, _ in
                            selectedDate = nil
                        }

                        GoldHistoryChartSection(
                            days: visibleRows.map(\.day),
                            calendar: calendar,
                            chartKey: "\(selectedKind.rawValue)-\(selectedRange.rawValue)-\(visibleRows.count)",
                            selectedDate: $selectedDate
                        )

                        GoldHistoryTableSection(
                            rows: newestFirstRows,
                            calendar: calendar
                        )

                        Text("Giá tham khảo từ vang.today. Ứng dụng lưu thêm giá mỗi ngày bạn mở app.")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        goldTradesLinkRow
                        emptyStateView
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .refreshable {
                await refresh(force: true)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Giá vàng trong nước")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: GoldTradesRoute.self) { route in
                GoldTradesView(autoOpenNewForm: route.autoOpenForm)
                    .environment(\.bottomBarRoom, 0)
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
        VStack(spacing: 0) {
            NavigationLink(value: GoldTradesRoute()) {
                HStack(spacing: 12) {
                    Image(systemName: "book.closed")
                        .symbolVariant(.none)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)

                    Text("Sổ vàng")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Image(systemName: "chevron.right")
                        .font(AppFont.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .symbolVariant(.none)
                .font(AppFont.hero)
                .foregroundStyle(LedgerColors.secondaryText)
                .accessibilityHidden(true)

            Text("Chưa có giá vàng.")
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let error = priceStore.lastError {
                Text(verbatim: error)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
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
                        .font(AppFont.strong)
                }
                .foregroundStyle(LedgerColors.onAccent)
                .padding(.horizontal, 24)
                .frame(minHeight: 48)
                .background(
                    LedgerColors.action,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
            .disabled(priceStore.isRefreshing)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private func quietErrorLine(_ message: String) -> some View {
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

private struct GoldSummarySection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let row: GoldHistoryRow
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Mua vào, đồng/lượng")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)

                AmountText(value: LedgerFormat.displayAmount(row.day.buy), smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(.primary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: row.day.buy)

                Text(verbatim: "Ngày \(LedgerFormat.dayMonthYear(row.day.day, calendar: calendar))")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)

            VStack(spacing: 0) {
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        sellColumn
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                        changeColumn
                    }
                    .padding(.vertical, 10)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        sellColumn
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 12)

                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(width: 0.5)

                        changeColumn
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

    private var sellColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Bán ra")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: LedgerFormat.displayPlainAmount(row.day.sell))
                .font(AppFont.heading)
                .foregroundStyle(.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private var changeColumn: some View {
        let deltaText: String
        let deltaColor: Color
        if let delta = row.buyDelta {
            deltaText = LedgerFormat.netPlainAmount(delta, showPlus: true)
            if delta > 0 {
                deltaColor = LedgerColors.moneyIn
            } else if delta < 0 {
                deltaColor = LedgerColors.moneyOut
            } else {
                deltaColor = LedgerColors.secondaryText
            }
        } else {
            deltaText = "\u{2013}"
            deltaColor = LedgerColors.secondaryText
        }

        return VStack(alignment: .leading, spacing: 4) {
            Text("So với ngày trước")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: deltaText)
                .font(AppFont.heading)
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

private struct GoldHistoryChartSection: View {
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
            pad = max(Double(span) * 0.24, 1_500_000)
        } else {
            pad = max(Double(maxVal) * 0.03, 2_000_000)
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
        VStack(alignment: .leading, spacing: 8) {
            topReadout

            Chart {
                ForEach(days, id: \.day) { day in
                    LineMark(
                        x: .value("Ngày", day.day),
                        y: .value("Giá", Double(day.sell)),
                        series: .value("Loại", GoldChartSeries.sell.rawValue)
                    )
                    .foregroundStyle(LedgerColors.goldSell)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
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

                if selectedDay == nil, let last = days.last {
                    PointMark(
                        x: .value("Ngày", last.day),
                        y: .value("Giá", Double(last.sell))
                    )
                    .foregroundStyle(LedgerColors.goldSell)
                    .symbolSize(days.count == 1 ? 42 : 18)

                    PointMark(
                        x: .value("Ngày", last.day),
                        y: .value("Giá", Double(last.buy))
                    )
                    .foregroundStyle(LedgerColors.goldBuy)
                    .symbolSize(days.count == 1 ? 42 : 18)
                }

                if let selectedDay {
                    RuleMark(x: .value("Ngày", selectedDay.day))
                        .foregroundStyle(LedgerColors.accent.opacity(0.25))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    PointMark(
                        x: .value("Ngày", selectedDay.day),
                        y: .value("Giá", Double(selectedDay.sell))
                    )
                    .foregroundStyle(LedgerColors.goldSell)
                    .symbolSize(48)

                    PointMark(
                        x: .value("Ngày", selectedDay.day),
                        y: .value("Giá", Double(selectedDay.buy))
                    )
                    .foregroundStyle(LedgerColors.goldBuy)
                    .symbolSize(48)
                }
            }
            .chartLegend(.hidden)
            .chartYScale(domain: yDomain)
            .chartXScale(domain: xDomain)
            .chartXSelection(value: $selectedDate)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(LedgerColors.separator)
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(verbatim: LedgerFormat.shortAxisAmount(amount))
                                .font(AppFont.axis)
                                .foregroundStyle(LedgerColors.secondaryText)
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
                                .foregroundStyle(LedgerColors.secondaryText)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                }
            }
            .frame(height: dynamicTypeSize.isAccessibilitySize ? 240 : 200)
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
        .sensoryFeedback(.selection, trigger: selectedDay?.day) { _, newValue in
            newValue != nil
        }
    }

    @ViewBuilder
    private var topReadout: some View {
        if let selectedDay {
            let readout = "Mua vào \(LedgerFormat.displayPlainAmount(selectedDay.buy)), bán ra \(LedgerFormat.displayPlainAmount(selectedDay.sell))"
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: LedgerFormat.dayMonthYear(selectedDay.day, calendar: calendar))
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .monospacedDigit()

                Text(verbatim: readout)
                    .font(AppFont.labelMedium)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(readout))
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        } else {
            // Names stay above the plot, where neither line can run through them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { legend }
                VStack(alignment: .leading, spacing: 4) { legend }
            }
            .font(AppFont.caption)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
    }

    @ViewBuilder
    private var legend: some View {
        ForEach(GoldChartSeries.allCases, id: \.self) { series in
            HStack(spacing: 6) {
                Capsule()
                    .fill(series.color)
                    .frame(width: 14, height: 2)
                    .accessibilityHidden(true)
                Text(verbatim: series.rawValue)
                    .foregroundStyle(series.color)
            }
        }
        Text("đồng/lượng")
            .foregroundStyle(LedgerColors.secondaryText)
    }
}

private struct GoldHistoryTableSection: View {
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
        VStack(alignment: .leading, spacing: 0) {
            if useStackedLayout {
                Text("Đơn vị: đồng/lượng")
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .padding(.bottom, 8)
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)
            } else {
                headerRow
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)
            }

            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                Group {
                    if useStackedLayout {
                        stackedRow(row)
                    } else {
                        horizontalRow(row)
                    }
                }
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
                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(height: 0.5)
                }
            }
        }
    }

    private var headerRow: some View {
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
        .foregroundStyle(LedgerColors.secondaryText)
        .padding(.vertical, 8)
        .accessibilityHidden(true)
    }

    private func horizontalRow(_ row: GoldHistoryRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            let year = spansYears ? "\n\(calendar.component(.year, from: row.day.day))" : ""
            Text(verbatim: LedgerFormat.dayMonth(row.day.day, calendar: calendar) + year)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .monospacedDigit()
                .lineLimit(spansYears ? 2 : 1)
                .minimumScaleFactor(0.8)
                .frame(width: dateColumnWidth, alignment: .leading)

            Text(verbatim: LedgerFormat.displayPlainAmount(row.day.buy))
                .font(AppFont.caption)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .trailing)

            Text(verbatim: LedgerFormat.displayPlainAmount(row.day.sell))
                .font(AppFont.caption)
                .foregroundStyle(LedgerColors.secondaryText)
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
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .monospacedDigit()

            VStack(alignment: .leading, spacing: 2) {
                Text("Mua vào")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                AmountText(value: LedgerFormat.displayPlainAmount(row.day.buy))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(.primary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Bán ra")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                AmountText(value: LedgerFormat.displayPlainAmount(row.day.sell))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(LedgerColors.secondaryText)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Thay đổi")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                AmountText(value: LedgerFormat.signedPlainDelta(row.buyDelta))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(deltaColor(row.buyDelta))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func deltaColor(_ delta: Int64?) -> Color {
        guard let delta, delta != 0 else { return LedgerColors.secondaryText }
        return delta > 0 ? LedgerColors.moneyIn : LedgerColors.moneyOut
    }
}
