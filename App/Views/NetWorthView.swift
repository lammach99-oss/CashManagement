import CashCore
import Charts
import SwiftData
import SwiftUI

struct NetWorthView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedRange: NetWorthSeries.Range = .month
    @State private var series = NetWorthSeries([], range: .month, today: Date(), calendar: LedgerFormat.vietnamCalendar)
    @State private var selectedDate: Date?
    @State private var errorMessage: String?

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        let calendar = LedgerFormat.vietnamCalendar
        let rangePhrase = Self.rangePhrase(for: selectedRange)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSummary(rangePhrase: rangePhrase)

                HistoryRangePicker(selection: $selectedRange)

                if series.points.count >= 2 {
                    NetWorthChartSection(
                        points: series.points,
                        changeSentence: changeSentence(rangePhrase: rangePhrase),
                        rangePhrase: rangePhrase,
                        calendar: calendar,
                        chartKey: "\(selectedRange.rawValue)-\(series.points.count)",
                        selectedDate: $selectedDate
                    )
                } else {
                    Text("Ứng dụng ghi lại một mốc tài sản mỗi ngày. Biểu đồ sẽ hiện từ ngày thứ hai.")
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 16)
                }

                Text("Tài sản cộng tiền cho vay, trừ khoản nợ.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .readableColumn()
        .clearsBottomBar()
        .background(LedgerColors.canvas.ignoresSafeArea())
        .navigationTitle("Biến động tài sản")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onLedgerRefresh { reload() }
        .onChange(of: selectedRange) { _, _ in
            selectedDate = nil
            reload()
        }
    }

    private func headerSummary(rangePhrase: String) -> some View {
        let latestNet = series.points.last?.net
        let valueText = latestNet.map { LedgerFormat.balanceAmount($0) } ?? "\u{2013}"
        let valueColor: Color = (latestNet ?? 0) < 0 ? LedgerColors.moneyOut : .primary
        let changeLine = series.points.count >= 2 ? changeSentence(rangePhrase: rangePhrase) : nil

        return VStack(alignment: .leading, spacing: 4) {
            AmountText(value: valueText, smallerCurrency: true)
                .font(AppFont.hero)
                .foregroundStyle(valueColor)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: latestNet ?? 0)
                .accessibilityLabel(latestNet != nil ? "Tài sản ròng, \(LedgerFormat.spoken(valueText))" : "Chưa có dữ liệu tài sản")

            if let changeLine {
                Text(verbatim: changeLine)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(changeColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(changeLine))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var changeColor: Color {
        guard !LedgerFormat.hidesAmounts, let amount = series.change?.amount else {
            return LedgerColors.secondaryText
        }
        return amount < 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText
    }

    private func changeSentence(rangePhrase: String) -> String {
        guard let change = series.change else { return "" }
        if LedgerFormat.hidesAmounts {
            return "Thay đổi \(LedgerFormat.maskedAmount) \(rangePhrase)"
        }
        if change.amount > 0 {
            return "Tăng \(LedgerFormat.plainAmount(change.amount)) \(rangePhrase)"
        }
        if change.amount < 0 {
            let drop = Int64(clamping: change.amount.magnitude)
            return "Giảm \(LedgerFormat.plainAmount(drop)) \(rangePhrase)"
        }
        return "Không đổi \(rangePhrase)"
    }

    @MainActor
    private func reload() {
        do {
            series = try NetWorth.load(range: selectedRange, in: context)
        } catch {
            selectedDate = nil
            series = NetWorthSeries([], range: selectedRange, today: Date(), calendar: LedgerFormat.vietnamCalendar)
            errorMessage = error.localizedDescription
        }
    }

    private static func rangePhrase(for range: NetWorthSeries.Range) -> String {
        switch range {
        case .month: return "trong 1 tháng"
        case .threeMonths: return "trong 3 tháng"
        case .year: return "trong 1 năm"
        case .all: return "từ trước đến nay"
        }
    }
}

private struct NetWorthChartSection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let points: [NetWorthSeries.Point]
    let changeSentence: String
    let rangePhrase: String
    let calendar: Calendar
    let chartKey: String
    @Binding var selectedDate: Date?

    private var selectedPoint: NetWorthSeries.Point? {
        guard let selectedDate, !points.isEmpty else { return nil }
        return points.min {
            abs($0.day.timeIntervalSince(selectedDate)) < abs($1.day.timeIntervalSince(selectedDate))
        }
    }

    private var voiceOverSummary: String {
        if LedgerFormat.hidesAmounts {
            return "Biểu đồ biến động tài sản \(rangePhrase), \(LedgerFormat.maskedAmountSpoken)."
        }
        guard let last = points.last,
              let minPoint = points.min(by: { $0.net < $1.net }),
              let maxPoint = points.max(by: { $0.net < $1.net }) else {
            return "Biểu đồ biến động tài sản."
        }
        let latestText = LedgerFormat.balanceAmount(last.net)
        let minText = LedgerFormat.balanceAmount(minPoint.net)
        let maxText = LedgerFormat.balanceAmount(maxPoint.net)
        let minDay = LedgerFormat.dayMonthYear(minPoint.day, calendar: calendar)
        let maxDay = LedgerFormat.dayMonthYear(maxPoint.day, calendar: calendar)
        let changeLower = changeSentence.isEmpty
            ? ""
            : ", \(changeSentence.prefix(1).lowercased())\(changeSentence.dropFirst())"
        return "Biểu đồ biến động tài sản \(rangePhrase). Hiện tại \(latestText)\(changeLower). Thấp nhất \(minText) ngày \(minDay), cao nhất \(maxText) ngày \(maxDay)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            selectionReadout

            Chart {
                ForEach(points, id: \.day) { point in
                    LineMark(
                        x: .value("Ngày", point.day),
                        y: .value("Tài sản ròng", Double(point.net))
                    )
                    .foregroundStyle(LedgerColors.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                if let selectedPoint {
                    RuleMark(x: .value("Ngày", selectedPoint.day))
                        .foregroundStyle(LedgerColors.accent.opacity(0.25))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .modifier(HistoryAxes(days: points.map(\.day), values: points.map(\.net),
                                  calendar: calendar, selectedDate: $selectedDate))
            .id(chartKey)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: chartKey)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(voiceOverSummary)
        }
        .sensoryFeedback(.selection, trigger: selectedPoint?.day) { _, newValue in
            newValue != nil
        }
    }

    @ViewBuilder
    private var selectionReadout: some View {
        if let selectedPoint {
            let dateText = LedgerFormat.dayMonthYear(selectedPoint.day, calendar: calendar)
            let amountText = LedgerFormat.balanceAmount(selectedPoint.net)

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: dateText)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.secondaryText)
                        AmountText(value: amountText)
                            .font(AppFont.labelStrong)
                            .foregroundStyle(selectedPoint.net < 0 ? LedgerColors.moneyOut : .primary)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: dateText)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.secondaryText)
                        AmountText(value: amountText)
                            .font(AppFont.labelStrong)
                            .foregroundStyle(selectedPoint.net < 0 ? LedgerColors.moneyOut : .primary)
                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LedgerFormat.spoken("Ngày \(dateText), \(amountText)"))
        } else {
            Color.clear
                .frame(height: 22)
                .accessibilityHidden(true)
        }
    }
}

struct HistoryRangePicker: View {
    @Binding var selection: NetWorthSeries.Range

    var body: some View {
        Picker("Khoảng thời gian", selection: $selection) {
            ForEach(NetWorthSeries.Range.allCases, id: \.self) { range in
                Text(Self.segmentTitle(for: range)).tag(range)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private static func segmentTitle(for range: NetWorthSeries.Range) -> String {
        switch range {
        case .month: return "1 tháng"
        case .threeMonths: return "3 tháng"
        case .year: return "1 năm"
        case .all: return "Tất cả"
        }
    }
}

struct HistoryAxes: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let days: [Date]
    let values: [Int64]
    let calendar: Calendar
    @Binding var selectedDate: Date?

    private var yBounds: (lower: Double, mid: Double, upper: Double) {
        guard let minVal = values.min(), let maxVal = values.max() else {
            return (0, 0.5, 1)
        }
        let minD = Double(minVal)
        let maxD = Double(maxVal)
        let span = maxD - minD
        let lower: Double
        let upper: Double
        if span > 0 {
            let pad = span * 0.12
            lower = minVal >= 0 ? max(0, minD - pad) : minD - pad
            upper = maxVal <= 0 ? min(0, maxD + pad) : maxD + pad
        } else {
            let pad = max(abs(maxD) * 0.05, 1_000_000)
            lower = minVal >= 0 ? max(0, minD - pad) : minD - pad
            upper = maxVal <= 0 && minVal < 0 ? min(0, maxD + pad) : maxD + pad
        }
        let safeUpper = max(upper, lower + 1)
        let mid = (lower + safeUpper) / 2
        return (lower, mid, safeUpper)
    }

    private var xDomain: ClosedRange<Date> {
        guard let first = days.first, let last = days.last, first < last else {
            let now = Date()
            return now...now.addingTimeInterval(86_400)
        }
        return first...last
    }

    private var xAxisDates: [Date] {
        guard !days.isEmpty else { return [] }
        let desired = dynamicTypeSize.isAccessibilitySize ? 3 : 4
        if days.count <= desired {
            return days
        }
        var indices: [Int] = []
        let lastIndex = days.count - 1
        for step in 0..<desired {
            let index = Int((Double(step) * Double(lastIndex) / Double(desired - 1)).rounded())
            if indices.last != index {
                indices.append(index)
            }
        }
        return indices.map { days[$0] }
    }

    func body(content: Content) -> some View {
        let bounds = yBounds
        let yMarks = [bounds.lower, bounds.mid, bounds.upper]
        let hidesAmounts = LedgerFormat.hidesAmounts

        content
            .chartLegend(.hidden)
            .chartYScale(domain: bounds.lower...bounds.upper)
            .chartXScale(domain: xDomain)
            .chartXSelection(value: $selectedDate)
            .chartYAxis {
                AxisMarks(position: .leading, values: yMarks) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(LedgerColors.separator)
                    if !hidesAmounts {
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(verbatim: Self.shortSignedAxisAmount(amount))
                                    .font(AppFont.axis)
                                    .foregroundStyle(LedgerColors.secondaryText)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: xAxisDates) { value in
                    // The outer dates stay inside the plot, or the chart drops the last one.
                    AxisValueLabel(anchor: value.index == 0 ? .topLeading : value.index == value.count - 1 ? .topTrailing : .top) {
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
    }

    private static func shortSignedAxisAmount(_ value: Double) -> String {
        let base = LedgerFormat.shortAxisAmount(value)
        if value <= -1 && base != "0" && base != LedgerFormat.maskedAmount {
            return "\u{2212}" + base
        }
        return base
    }
}
