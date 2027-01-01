import CashCore
import Charts
import SwiftData
import SwiftUI

struct AssetPerformanceSection: View {
    @Environment(\.modelContext) private var context
    let asset: AssetSnapshot
    let referenceNow: Date
    let onRefreshPrices: () async -> Void

    @State private var range: NetWorthSeries.Range = .month
    @State private var history: AssetHistory?
    @State private var errorMessage: String?
    @State private var editingCapital = false
    @State private var retry = 0
    @State private var handledRetry = 0

    struct Anchor: Hashable {
        let id: PersistentIdentifier
    }

    private struct Request: Equatable {
        let date: Date
        let range: NetWorthSeries.Range
        let ids: Set<String>
        let retry: Int
    }

    private var missingToday: Bool {
        asset.updatedAt == nil || asset.hasUnpricedHolding || history?.performance.summary.value == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let history {
                summary(history)
                HistoryRangePicker(selection: $range)
                    .frame(minHeight: 44)

                VStack(alignment: .leading, spacing: 12) {
                    PerformanceChart(history: history, missingToday: missingToday)
                    let error = errorMessage ?? history.priceError
                    if let message = error ?? (history.pricesMissing ? "Chưa có đủ giá cho các ngày." : nil) {
                        let canFetch = missingToday || !history.performance.missingCoins.isDisjoint(with: Coins.all.map(\.id))
                        status(message, canRetry: canFetch && !history.pricesLoading)
                    }
                    PerformanceDays(history: history, missingToday: missingToday)
                        .padding(.top, 4)
                }
                .id(range)
            } else if let errorMessage {
                status(errorMessage, canRetry: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $editingCapital) {
            if let history {
                CapitalSheet(id: asset.id, history: history)
            }
        }
        .task(id: Request(date: referenceNow, range: range, ids: asset.holdings.coinIDs, retry: retry)) {
            // History saves do not publish a ledger revision. Always reread on reappearance.
            let force = retry != handledRetry
            handledRetry = retry
            #if DEBUG
            if history == nil && DemoScreen.variant == .capitalForm { editingCapital = true }
            #endif
            load()
            if force && missingToday {
                await onRefreshPrices()
                guard !Task.isCancelled else { return }
                load()
            }
            var refresh = force
            while let history, !history.coinIDs.isEmpty, !Task.isCancelled {
                let due = CoinHistory.nextClose(after: Date())
                let ids = history.performance.missingCoins.intersection(Coins.all.map(\.id))
                if !ids.isEmpty {
                    await PriceStore.shared.refreshHistory(ids, force: refresh, in: context)
                    guard !Task.isCancelled else { return }
                    load()
                }
                refresh = false
                let wake = ids.isEmpty ? due : min(due, PriceStore.shared.historyRetry(ids) ?? due)
                do { try await Task.sleep(for: .seconds(max(0, wake.timeIntervalSinceNow))) }
                catch { return }
                load()
            }
        }
    }

    private func load() {
        do {
            history = try AssetPerformanceStore.load(asset.id, range: range, in: context)
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            history = nil
            errorMessage = error.localizedDescription
        }
    }

    private func status(_ message: String, canRetry: Bool) -> some View {
        HStack {
            Text(verbatim: message)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if canRetry {
                Button { retry += 1 } label: {
                    Text("Thử lại")
                        .font(AppFont.labelStrong)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func summary(_ history: AssetHistory) -> some View {
        let total = history.performance.summary
        let manual = history.kind == .coins || history.kind == .typed
        if manual && history.capital == nil {
            Button { editingCapital = true } label: {
                HStack {
                    Text("Nhập vốn để xem lời lỗ và ROI")
                        .font(AppFont.rowTitle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else if history.kind != .balance {
            let profit = missingToday ? nil : total.profit
            let color = PerformanceFormat.color(profit)
            let label = LedgerFormat.hidesAmounts ? "Lời lỗ" : profit.map { $0 < 0 ? "Lỗ" : "Lời" } ?? "Lời lỗ"
            WalletFigures(items: [
                .init("Vốn", total.capital.map { LedgerFormat.displayPlainAmount($0) } ?? "–", LedgerColors.accent,
                      edit: manual ? { editingCapital = true } : nil),
                .init(label, profit.map { LedgerFormat.netPlainAmount($0, showPlus: true) } ?? "–", color),
                .init("ROI", missingToday ? "–" : total.roi.map(PerformanceFormat.percent) ?? "–", color)
            ])
            if history.kind == .book, let realised = total.realised, realised != 0 {
                let title = LedgerFormat.hidesAmounts ? "Đã chốt" : realised < 0 ? "Lỗ đã chốt" : "Lời đã chốt"
                let line = "\(title) \(LedgerFormat.netAmount(realised))"
                Text(verbatim: line)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityLabel(LedgerFormat.spoken(line))
            }
        }
    }
}

enum PerformanceFormat {
    static func color(_ value: Int64?) -> Color {
        guard !LedgerFormat.hidesAmounts, let value, value != 0 else { return LedgerColors.secondaryText }
        return value < 0 ? LedgerColors.moneyOut : LedgerColors.moneyIn
    }

    static func percent(_ value: Double) -> String {
        percent(value, hidden: LedgerFormat.hidesAmounts)
    }

    static func percent(_ value: Double, hidden: Bool) -> String {
        guard !hidden else { return LedgerFormat.maskedAmount }
        let value = (value * 10).rounded() / 10
        let sign = value > 0 ? "+" : value < 0 ? "−" : ""
        return sign + abs(value).formatted(.number.locale(LedgerFormat.locale).precision(.fractionLength(1))) + "%"
    }

    static func change(_ amount: Int64, _ percent: Double?) -> String {
        let money = LedgerFormat.netAmount(amount)
        guard let percent else { return money }
        return "\(money)  \(Self.percent(percent))"
    }
}

private struct PerformanceChart: View {
    let history: AssetHistory
    let missingToday: Bool
    @State private var selection: Date?
    private let calendar = Prices.calendar
    private let valueStroke = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
    private let capitalStroke = StrokeStyle(lineWidth: 1.5, dash: [5, 4])

    var body: some View {
        let series = history.performance
        let points = missingToday ? Array(series.points.dropLast()) : series.points
        let selected = selection.flatMap { date in
            points.min { abs($0.day.timeIntervalSince(date)) < abs($1.day.timeIntervalSince(date)) }
        }

        VStack(alignment: .leading, spacing: 8) {
            if let point = selected ?? series.points.last {
                readout(point).padding(.bottom, 6)
            }

            if points.count >= 2 {
                let capital = points.compactMap(\.capital)
                let drawsCapital = capital.count >= 2
                Chart {
                    ForEach(points, id: \.day) { point in
                        LineMark(x: .value("Ngày", point.day), y: .value("Giá trị", Double(point.value)),
                                 series: .value("Loại", "Giá trị"))
                            .foregroundStyle(LedgerColors.accent)
                            .lineStyle(valueStroke)
                        if drawsCapital, let cost = point.capital {
                            LineMark(x: .value("Ngày", point.day), y: .value("Giá trị", Double(cost)),
                                     series: .value("Loại", "Vốn"))
                                .foregroundStyle(LedgerColors.secondaryText)
                                .lineStyle(capitalStroke)
                        }
                    }
                    if let selected {
                        RuleMark(x: .value("Ngày", selected.day))
                            .foregroundStyle(LedgerColors.accent.opacity(0.25))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .modifier(HistoryAxes(days: points.map(\.day), values: points.map(\.value) + (drawsCapital ? capital : []),
                                      calendar: calendar, selectedDate: $selection))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(chartSummary(points, capital: drawsCapital))

                if drawsCapital {
                    HStack(spacing: 16) {
                        legend("Giá trị", stroke: valueStroke, color: LedgerColors.accent)
                        legend("Vốn", stroke: capitalStroke, color: LedgerColors.secondaryText)
                    }
                    .accessibilityHidden(true)
                }
            } else {
                Text("Biểu đồ sẽ hiện khi có đủ hai ngày.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func readout(_ point: AssetPerformance.Point) -> some View {
        let series = history.performance
        let today = point.day == series.points.last?.day
        let missing = !point.quoted || (today && missingToday)
        let profit: Int64?
        let roi: Double?
        if today {
            // The gold ledger rounds combined profit separately from cost and value.
            profit = missing ? nil : series.summary.profit
            roi = series.summary.roi
        } else if !missing, let capital = point.capital {
            let gain = Int128(point.value) - Int128(capital)
            profit = Int64(clamping: gain)
            roi = capital > 0 ? Double(gain) * 100 / Double(capital) : nil
        } else {
            profit = nil
            roi = nil
        }
        return PerformanceRow(day: point.day, value: missing ? "–" : LedgerFormat.balanceAmount(point.value),
                              color: LedgerColors.accent, detail: profit.map { PerformanceFormat.change($0, roi) },
                              detailColor: PerformanceFormat.color(profit), loading: history.pricesLoading)
    }

    private func legend(_ label: String, stroke: StrokeStyle, color: Color) -> some View {
        HStack(spacing: 6) {
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: 24, y: 0))
            }
            .stroke(color, style: stroke)
            .frame(width: 24, height: 1)
            Text(label)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
        }
    }

    private func chartSummary(_ points: [AssetPerformance.Point], capital: Bool) -> String {
        let title = history.kind == .balance ? "Biểu đồ số dư" : capital ? "Biểu đồ giá trị và vốn" : "Biểu đồ giá trị"
        guard !LedgerFormat.hidesAmounts, let first = points.first(where: { $0.quoted }),
              let last = points.last(where: { $0.quoted }) else {
            return "\(title), \(LedgerFormat.maskedAmountSpoken)"
        }
        let start = LedgerFormat.dayMonthYear(first.day, calendar: calendar)
        let end = LedgerFormat.dayMonthYear(last.day, calendar: calendar)
        return "\(title), ngày \(start) là \(LedgerFormat.balanceAmount(first.value)), ngày \(end) là \(LedgerFormat.balanceAmount(last.value))."
    }
}

private struct PerformanceDays: View {
    let history: AssetHistory
    let missingToday: Bool
    @State private var limit = 7

    private struct Row {
        let day: Date
        let amount: Int64?
        let percent: Double?
    }

    private var rows: [Row] {
        let series = history.performance
        let balance = history.kind == .balance
        var result = [Row]()
        for (index, day) in series.days.enumerated() {
            let today = day.day == series.points.last?.day
            let changed = index + 1 < series.days.count && series.days[index + 1].value != day.value
            guard today || (balance ? changed : day.gain != 0) else { continue }
            let amount = balance ? day.value : day.gain
            result.append(Row(day: day.day, amount: today && missingToday ? nil : amount, percent: day.percent))
            if result.count > limit { break }
        }
        return result
    }

    var body: some View {
        let balance = history.kind == .balance
        let days = rows
        VStack(alignment: .leading, spacing: 0) {
            Text(balance ? "Số dư theo ngày" : "Theo ngày")
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.accent)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 6)
            ForEach(days.prefix(limit), id: \.day) { row in
                let value = row.amount.map { balance ? LedgerFormat.balanceAmount($0) : LedgerFormat.netAmount($0) }
                let color = balance ? LedgerColors.accent : PerformanceFormat.color(row.amount)
                PerformanceRow(day: row.day, value: value ?? "–", color: color,
                               detail: balance || row.amount == nil ? nil : row.percent.map(PerformanceFormat.percent),
                               detailColor: color)
                    .padding(.vertical, 6)
                    .frame(minHeight: 44)
            }
            if days.count > limit {
                Button { limit += 30 } label: {
                    Text("Xem thêm")
                        .font(AppFont.labelMedium)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct PerformanceRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let day: Date
    let value: String
    let color: Color
    let detail: String?
    let detailColor: Color
    var loading = false

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            HStack(spacing: 8) {
                Text(verbatim: LedgerFormat.dayMonthYear(day, calendar: Prices.calendar))
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.secondaryText)
                if loading {
                    ProgressView().controlSize(.small)
                }
            }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 2) {
                AmountText(value: value)
                    .font(AppFont.tableStrong)
                    .foregroundStyle(color)
                if let detail {
                    Text(verbatim: detail)
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(detailColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: stacked ? .leading : .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenRow)
    }

    private var spokenRow: String {
        let date = LedgerFormat.dayMonthYear(day, calendar: Prices.calendar)
        let amount = value == "–" ? "Chưa có dữ liệu" : value
        let parts: [String?] = ["Ngày \(date)", amount, detail, loading ? "Đang tải giá" : nil]
        return LedgerFormat.spoken(parts.compactMap { $0 }.joined(separator: ", "))
    }
}
