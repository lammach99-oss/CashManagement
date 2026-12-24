import CashCore
import Charts
import SwiftUI

struct ReportChartCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let buckets: [ReportBucket]
    let period: ReportPeriod
    let calendar: Calendar
    let chartKey: String

    private var barWidth: CGFloat {
        switch period {
        case .month: return 18
        case .quarter: return 24
        case .year: return 8
        }
    }

    private var bucketLabels: [String] {
        buckets.map { LedgerFormat.bucketAxisLabel($0, period: period, calendar: calendar) }
    }

    private var xAxisLabels: [String] {
        if dynamicTypeSize.isAccessibilitySize && period == .year {
            return bucketLabels.enumerated()
                .filter { $0.offset % 3 == 0 }
                .map(\.element)
        }
        return bucketLabels
    }

    private var entries: [ChartEntry] {
        var result: [ChartEntry] = []
        result.reserveCapacity(buckets.count * 2)
        for (index, bucket) in buckets.enumerated() {
            let label = LedgerFormat.bucketAxisLabel(bucket, period: period, calendar: calendar)
            result.append(ChartEntry(
                id: "\(index)-in",
                label: label,
                series: .incoming,
                amount: bucket.incoming
            ))
            result.append(ChartEntry(
                id: "\(index)-out",
                label: label,
                series: .outgoing,
                amount: bucket.outgoing
            ))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            legend

            Chart(entries) { entry in
                BarMark(
                    x: .value("Kỳ", entry.label),
                    y: .value("Số tiền", Double(entry.amount)),
                    width: .fixed(barWidth)
                )
                .foregroundStyle(entry.series.color)
                .position(
                    by: .value("Loại", entry.series.rawValue),
                    axis: .horizontal,
                    span: .fixed(barWidth * 2 + 4)
                )
                .clipShape(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 4,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 4,
                        style: .continuous
                    )
                )
            }
            .chartLegend(.hidden)
            .chartXScale(domain: bucketLabels)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.primary.opacity(0.1))
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text(verbatim: LedgerFormat.shortAxisAmount(amount))
                                .font(AppFont.axis)
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: xAxisLabels) { value in
                    AxisValueLabel {
                        if let label = value.as(String.self) {
                            Text(verbatim: label)
                                .font(AppFont.axis)
                                .foregroundStyle(Color(uiColor: .secondaryLabel))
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
                    ForEach(buckets, id: \.start) { bucket in
                        Text(LedgerFormat.bucketAccessibilityLabel(bucket, period: period, calendar: calendar))
                    }
                }
            }
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    @ViewBuilder
    private var legend: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    legendItems
                }
            } else {
                HStack(spacing: 16) {
                    legendItems
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var legendItems: some View {
        ForEach(ChartSeries.allCases, id: \.self) { series in
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(series.color)
                    .frame(width: 10, height: 10)
                Text(series.rawValue)
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private enum ChartSeries: String, CaseIterable {
    case incoming = "Tiền vào"
    case outgoing = "Tiền ra"

    var color: Color {
        switch self {
        case .incoming: return LedgerColors.chartIn
        case .outgoing: return LedgerColors.chartOut
        }
    }
}

private struct ChartEntry: Identifiable {
    let id: String
    let label: String
    let series: ChartSeries
    let amount: Int64
}

struct ReportTableCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var nameColumnWidth: CGFloat = 86

    let buckets: [ReportBucket]
    let period: ReportPeriod
    let calendar: Calendar
    let canSelectBucket: (ReportBucket) -> Bool
    let onSelectBucket: (ReportBucket) -> Void

    private var showsNavigationChevron: Bool {
        period != .month
    }

    var body: some View {
        VStack(spacing: 0) {
            if !dynamicTypeSize.isAccessibilitySize {
                headerRow
                Divider()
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
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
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
        .padding(.horizontal, 16)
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
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                AmountText(value: LedgerFormat.unsignedAmount(bucket.incoming))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(bucket.incoming > 0 ? LedgerColors.moneyIn : .secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)

                AmountText(value: LedgerFormat.unsignedAmount(bucket.outgoing))
                    .font(AppFont.tableStrong)
                    .foregroundStyle(bucket.outgoing > 0 ? LedgerColors.moneyOut : .secondary)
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
                    .font(AppFont.strong)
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
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tiền vào")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                    AmountText(value: LedgerFormat.unsignedAmount(bucket.incoming))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(bucket.incoming > 0 ? LedgerColors.moneyIn : .secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Tiền ra")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                    AmountText(value: LedgerFormat.unsignedAmount(bucket.outgoing))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(bucket.outgoing > 0 ? LedgerColors.moneyOut : .secondary)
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
