import CashCore
import Charts
import SwiftUI

struct ReportChartCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let buckets: [ReportBucket]
    let period: ReportPeriod
    let calendar: Calendar
    let today: Int?
    let chartKey: String

    @ScaledMetric(relativeTo: .caption2) private var columnWidth: CGFloat = 38
    @State private var selectedLabel: String?

    private struct ChartBar: Identifiable {
        let index: Int
        let label: String
        let bucket: ReportBucket

        var id: Int { index }
    }

    private var bars: [ChartBar] {
        buckets.enumerated().map { index, bucket in
            ChartBar(index: index, label: axisLabel(for: bucket), bucket: bucket)
        }
    }

    private var allLabels: [String] {
        bars.map(\.label)
    }

    private var barWidth: MarkDimension {
        period == .quarter ? .fixed(32) : .ratio(0.55)
    }

    private var maxOutgoing: Int64 {
        buckets.map(\.outgoing).max() ?? 0
    }

    private var yUpperBound: Double {
        maxOutgoing > 0 ? Double(maxOutgoing) * 1.12 : 1
    }

    private var xAxisLabels: [String] {
        guard period == .year, dynamicTypeSize.isAccessibilitySize else { return allLabels }
        return [0, 3, 6, 9].filter(bars.indices.contains).map { bars[$0].label }
    }

    private var selectedBar: ChartBar? {
        guard let selectedLabel else { return nil }
        return bars.first { $0.label == selectedLabel }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            selectionReadout

            if period == .month {
                monthStrip
                    .id(chartKey)
            } else {
                periodChart
            }
        }
        .onChange(of: chartKey) { _, _ in
            selectedLabel = nil
        }
        .sensoryFeedback(.selection, trigger: selectedBar?.id) { _, newValue in
            newValue != nil
        }
    }

    private var monthStrip: some View {
        let strip = MonthStrip(outgoing: buckets.map(\.outgoing), today: today)
        let peak = CGFloat(max(1, maxOutgoing))
        let hidden = LedgerFormat.hidesAmounts
        // Only a full-width page lets the strip run to the edge of the screen.
        let bleed: CGFloat = widthClass == .compact ? 20 : 0
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(bars.prefix(strip.count)) { bar in
                        dayColumn(bar, peak: peak, hidden: hidden)
                            .id(bar.label)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, bleed, for: .scrollContent)
            .padding(.horizontal, -bleed)
            .onAppear {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(String(strip.openingDay), anchor: .trailing)
                    #if DEBUG
                    if DemoScreen.variant == .reportDay, let today,
                       buckets.indices.contains(today - 1), buckets[today - 1].outgoing > 0 {
                        selectedLabel = String(today)
                    }
                    #endif
                }
            }
            .onChange(of: strip.openingDay) { _, day in
                proxy.scrollTo(String(day), anchor: .trailing)
            }
        }
    }

    private func dayColumn(_ bar: ChartBar, peak: CGFloat, hidden: Bool) -> some View {
        let amount = bar.bucket.outgoing
        let weekday = calendar.component(.weekday, from: bar.bucket.start)
        let selected = selectedLabel == bar.label
        return Button {
            selectedLabel = selected ? nil : bar.label
        } label: {
            VStack(spacing: 0) {
                VStack(spacing: 4) {
                    if !hidden {
                        Text(verbatim: amount > 0 ? MonthStrip.shortAmount(amount) : " ")
                            .font(AppFont.axis.weight(.medium))
                            .foregroundStyle(LedgerColors.action)
                            .fixedSize()
                            .padding(.horizontal, 1)
                    }
                    UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                        .fill(LedgerColors.moneyOut)
                        .frame(width: 24, height: 118 * CGFloat(amount) / peak)
                        .opacity(selectedLabel == nil || selected ? 1 : 0.35)
                }
                .padding(.top, 118 * (1 - CGFloat(amount) / peak))
                .frame(minWidth: columnWidth)
                .padding(.bottom, 1.5)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(LedgerColors.accent).frame(height: 1.5)
                }

                Text(verbatim: bar.label)
                    .foregroundStyle(amount > 0 ? LedgerColors.action : LedgerColors.secondaryText)
                    .padding(.top, 5)
                Text(verbatim: weekday == 1 ? "CN" : "T\(weekday)")
                    .foregroundStyle(LedgerColors.secondaryText)
                    .padding(.top, 2)
            }
            .font(AppFont.axis)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chartAccessibilityLabel(for: bar.bucket))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var periodChart: some View {
        Chart {
            ForEach(bars) { bar in
                BarMark(
                    x: .value("Kỳ", bar.label),
                    y: .value("Tiền ra", Double(bar.bucket.outgoing)),
                    width: barWidth
                )
                .foregroundStyle(LedgerColors.moneyOut)
                .opacity(selectedBar == nil || selectedBar?.id == bar.id ? 1 : 0.35)
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 3,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 3,
                        style: .continuous
                    )
                )
            }

            RuleMark(y: .value("Mốc", 0.0))
                .foregroundStyle(LedgerColors.accent)
                .lineStyle(StrokeStyle(lineWidth: 1.5))

            if let selectedBar {
                RuleMark(x: .value("Kỳ", selectedBar.label))
                    .foregroundStyle(LedgerColors.accent.opacity(0.25))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: allLabels)
        .chartYScale(domain: 0...yUpperBound)
        .chartYAxis(.hidden)
        .chartXSelection(value: $selectedLabel)
        .chartXAxis {
            // A text axis labels every category whatever values it is given, so leave some out here.
            AxisMarks { value in
                if let label = value.as(String.self), xAxisLabels.contains(label) {
                    AxisValueLabel {
                        Text(verbatim: label)
                            .font(AppFont.axis)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
        .frame(height: dynamicTypeSize.isAccessibilitySize ? 180 : 150)
        .transaction { $0.animation = nil }
        .id(chartKey)
        .transition(.opacity)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: chartKey)
        .accessibilityRepresentation {
            VStack {
                ForEach(buckets, id: \.start) { bucket in
                    Text(verbatim: chartAccessibilityLabel(for: bucket))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tiền ra")
        }
    }

    @ViewBuilder
    private var selectionReadout: some View {
        if let selectedBar {
            let bucket = selectedBar.bucket
            let title = selectionTitle(for: bucket)
            let amountText = LedgerFormat.displayAmount(bucket.outgoing)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "\(title),")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                AmountText(value: amountText)
                    .font(AppFont.labelStrong)
                    .foregroundStyle(bucket.outgoing > 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 20)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(LedgerFormat.spoken("\(title), tiền ra \(amountText)"))
        } else {
            Text(verbatim: " ")
                .font(AppFont.label)
                .frame(minHeight: 20)
                .accessibilityHidden(true)
        }
    }

    private func axisLabel(for bucket: ReportBucket) -> String {
        switch period {
        case .month:
            return "\(calendar.component(.day, from: bucket.start))"
        case .quarter, .year:
            return "T\(calendar.component(.month, from: bucket.start))"
        }
    }

    private func selectionTitle(for bucket: ReportBucket) -> String {
        switch period {
        case .month:
            return "Ngày \(LedgerFormat.dayMonth(bucket.start, calendar: calendar))"
        case .quarter, .year:
            return "Tháng \(calendar.component(.month, from: bucket.start))"
        }
    }

    private func chartAccessibilityLabel(for bucket: ReportBucket) -> String {
        let title: String
        switch period {
        case .month:
            title = "Ngày \(LedgerFormat.shortDate(bucket.start, calendar: calendar))"
        case .quarter, .year:
            title = "Tháng \(calendar.component(.month, from: bucket.start))"
        }
        let amount = LedgerFormat.spoken(LedgerFormat.displayAmount(bucket.outgoing))
        return "\(title), tiền ra \(amount)"
    }
}

struct ReportTableCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var nameColumnWidth: CGFloat = 88

    let buckets: [ReportBucket]
    let period: ReportPeriod
    let calendar: Calendar
    let canSelectBucket: (ReportBucket) -> Bool
    let onSelectBucket: (ReportBucket) -> Void

    private var showsNavigationChevron: Bool {
        period != .month
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(period == .month ? "Theo tuần" : "Theo tháng")
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                if !dynamicTypeSize.isAccessibilitySize {
                    headerRow
                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(height: 0.5)
                }

                ForEach(Array(buckets.enumerated()), id: \.element.start) { index, bucket in
                    let canTap = showsNavigationChevron && canSelectBucket(bucket)
                    if canTap {
                        Button {
                            onSelectBucket(bucket)
                        } label: {
                            bucketRow(bucket, isTappable: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel(accessibilityLabel(for: bucket))
                        .accessibilityHint("Mở báo cáo tháng này")
                    } else {
                        bucketRow(bucket, isTappable: false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(accessibilityLabel(for: bucket))
                    }

                    if index < buckets.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                    }
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Text(period == .month ? "Ngày" : "Tháng")
                .frame(width: nameColumnWidth, alignment: .leading)
            Text("Tiền vào")
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text("Tiền ra")
                .frame(maxWidth: .infinity, alignment: .trailing)
            if showsNavigationChevron {
                Color.clear
                    .frame(width: 10, height: 1)
            }
        }
        .font(AppFont.caption)
        .foregroundStyle(LedgerColors.secondaryText)
        .padding(.vertical, 8)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func bucketRow(_ bucket: ReportBucket, isTappable: Bool) -> some View {
        let name = LedgerFormat.bucketRowName(bucket, period: period, calendar: calendar)
        let isEmpty = bucket.incoming == 0 && bucket.outgoing == 0

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stackedRow(name: name, bucket: bucket, isEmpty: isEmpty, isTappable: isTappable)
            } else {
                horizontalRow(name: name, bucket: bucket, isEmpty: isEmpty, isTappable: isTappable)
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func horizontalRow(
        name: String,
        bucket: ReportBucket,
        isEmpty: Bool,
        isTappable: Bool
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: name)
                .font(AppFont.table)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: nameColumnWidth, alignment: .leading)

            if isEmpty {
                Text(verbatim: "\u{2013}")
                    .font(AppFont.table)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                AmountText(value: LedgerFormat.displayPlainAmount(bucket.incoming))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(bucket.incoming > 0 ? LedgerColors.moneyIn : LedgerColors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .trailing)

                AmountText(value: LedgerFormat.displayPlainAmount(bucket.outgoing))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(bucket.outgoing > 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if showsNavigationChevron {
                Image(systemName: "chevron.right")
                    .font(AppFont.caption)
                    .foregroundStyle(.tertiary)
                    .frame(width: 10, alignment: .trailing)
                    .opacity(isTappable ? 1 : 0)
                    .accessibilityHidden(true)
            }
        }
    }

    private func stackedRow(
        name: String,
        bucket: ReportBucket,
        isEmpty: Bool,
        isTappable: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: name)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if isTappable {
                    Image(systemName: "chevron.right")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }

            if isEmpty {
                Text(verbatim: "\u{2013}")
                    .font(AppFont.table)
                    .foregroundStyle(LedgerColors.secondaryText)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tiền vào")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                    AmountText(value: LedgerFormat.displayPlainAmount(bucket.incoming))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(bucket.incoming > 0 ? LedgerColors.moneyIn : LedgerColors.secondaryText)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Tiền ra")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                    AmountText(value: LedgerFormat.displayPlainAmount(bucket.outgoing))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(bucket.outgoing > 0 ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func accessibilityLabel(for bucket: ReportBucket) -> String {
        if bucket.incoming == 0 && bucket.outgoing == 0 {
            let name = LedgerFormat.bucketRowName(bucket, period: period, calendar: calendar)
            return "\(name), không có giao dịch"
        }
        return LedgerFormat.bucketAccessibilityLabel(bucket, period: period, calendar: calendar)
    }
}
