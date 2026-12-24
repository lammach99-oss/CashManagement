import CashCore
import Combine
import SwiftData
import SwiftUI
import UIKit

struct ReportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

    @State private var snapshots: [NoticeSnapshot] = []
    @State private var outgoingCategories: [SpendingCategory] = []
    @State private var navigationPath: [ReportDestination] = []
    @State private var referenceNow = Date()
    @State private var period: ReportPeriod = Self.initialPeriod()
    @State private var periodStart: Date?
    @State private var showingSheetSync = false
    @State private var errorMessage: String?
    #if DEBUG
    @State private var didApplyDemoScreen = false
    @State private var pendingScrollToCategory = false
    #endif

    private var sheetSync: SheetSync { SheetSync.shared }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        let calendar = LedgerFormat.calendar
        let currentStart = Report.start(of: period, containing: referenceNow, calendar: calendar)
        let oldestDate = snapshots.map(\.receivedAt).min()
        let earliestStart = oldestDate.map {
            min(Report.start(of: period, containing: $0, calendar: calendar), currentStart)
        } ?? currentStart
        let effectiveStart = resolvedStart(
            earliestStart: earliestStart,
            currentStart: currentStart,
            calendar: calendar
        )
        let isRunningPeriod = effectiveStart == currentStart
        let ledgerItems = snapshots.map(\.ledgerItem)
        let report = Report.make(ledgerItems, period: period, start: effectiveStart, calendar: calendar)
        let hasCountedItems = snapshots.contains {
            $0.isCounted && $0.receivedAt >= report.start && $0.receivedAt < report.end
        }
        let snapshotsByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
        let categoryRows = buildCategoryRows(
            ledgerItems: ledgerItems,
            from: report.start,
            to: report.end
        )
        let periodTitle = LedgerFormat.periodTitle(effectiveStart, period: period, calendar: calendar)
        let topExpenses = Report.largestOutgoing(
            ledgerItems,
            from: report.start,
            to: report.end,
            limit: 5
        ).compactMap { snapshotsByID[$0] }
        let previousStart = Report.shift(effectiveStart, by: -1, period: period, calendar: calendar)
        let currentMonthStart = Report.start(of: .month, containing: referenceNow, calendar: calendar)
        let earliestMonthStart = oldestDate.map {
            min(Report.start(of: .month, containing: $0, calendar: calendar), currentMonthStart)
        } ?? currentMonthStart

        NavigationStack(path: $navigationPath) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        WalletSegmentedControl(
                            options: ReportPeriod.allCases,
                            selection: period,
                            title: Self.periodTitle
                        ) { newPeriod in
                            selectPeriod(newPeriod, from: effectiveStart, calendar: calendar)
                        }

                        ReportPeriodRow(
                            title: periodTitle,
                            period: period,
                            canGoPrevious: effectiveStart > earliestStart,
                            canGoNext: effectiveStart < currentStart,
                            onPrevious: {
                                let previous = Report.shift(effectiveStart, by: -1, period: period, calendar: calendar)
                                periodStart = max(previous, earliestStart)
                            },
                            onNext: {
                                let next = Report.shift(effectiveStart, by: 1, period: period, calendar: calendar)
                                periodStart = next >= currentStart ? nil : next
                            }
                        )

                        ReportPocketCard(
                            report: report,
                            period: period,
                            effectiveStart: effectiveStart,
                            previousStart: previousStart,
                            isRunningPeriod: isRunningPeriod,
                            calendar: calendar
                        )

                        if hasCountedItems {
                            ReportChartCard(
                                buckets: report.buckets,
                                period: period,
                                calendar: calendar,
                                chartKey: "\(period.rawValue)-\(effectiveStart.timeIntervalSinceReferenceDate)"
                            )

                            ReportTableCard(
                                buckets: report.buckets,
                                period: period,
                                calendar: calendar,
                                canSelectBucket: { bucket in
                                    bucket.start >= earliestMonthStart && bucket.start <= currentMonthStart
                                },
                                onSelectBucket: { bucket in
                                    openMonth(bucket, currentMonthStart: currentMonthStart, calendar: calendar)
                                }
                            )

                            if !categoryRows.isEmpty {
                                ReportCategoryCard(
                                    rows: categoryRows,
                                    totalOutgoing: report.outgoing,
                                    periodTitle: periodTitle,
                                    start: report.start,
                                    end: report.end
                                )
                                .id("report-category-card")
                                .onAppear {
                                    #if DEBUG
                                    if pendingScrollToCategory {
                                        pendingScrollToCategory = false
                                        Task { @MainActor in
                                            scrollProxy.scrollTo("report-category-card", anchor: .top)
                                        }
                                    }
                                    #endif
                                }
                            }

                            if !topExpenses.isEmpty {
                                ReportTopExpensesCard(
                                    snapshots: topExpenses,
                                    calendar: calendar
                                )
                            }
                        } else {
                            Text("Không có giao dịch trong kỳ này.")
                                .font(AppFont.label)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 32)
                                .background(
                                    LedgerColors.surface,
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                                )
                        }

                        if let footer = LedgerFormat.exclusionFooter(
                            reviewCount: report.reviewCount,
                            duplicateCount: report.duplicateCount
                        ) {
                            Text(footer)
                                .font(AppFont.label)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .onAppear {
                    reload()
                    #if DEBUG
                    applyDemoScreenIfNeeded(scrollProxy: scrollProxy)
                    #endif
                }
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Báo cáo")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    sheetToolbarButton
                }
            }
            .navigationDestination(for: ReportDestination.self) { destination in
                switch destination {
                case .transaction(let initial):
                    TransactionDetailView(
                        initialSnapshot: initial,
                        latestSnapshot: snapshots.first { $0.id == initial.id },
                        calendar: calendar,
                        onReprocess: reprocessNotice,
                        onDelete: deleteNotice
                    )
                case .category(let drilldown):
                    CategoryTransactionsView(
                        drilldown: drilldown,
                        allSnapshots: snapshots,
                        referenceNow: referenceNow,
                        calendar: calendar
                    )
                }
            }
            .sheet(isPresented: $showingSheetSync) {
                GoogleSheetView()
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reload()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in
            reload()
        }
        .onReceive(Publishers.Merge3(
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
            NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
        ).receive(on: DispatchQueue.main)) { _ in
            referenceNow = Date()
        }
    }

    private var sheetToolbarButton: some View {
        let isFailed: Bool
        if case .failed = sheetSync.status {
            isFailed = true
        } else {
            isFailed = false
        }
        return Button {
            showingSheetSync = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "tablecells")
                    .overlay(alignment: .topTrailing) {
                        if isFailed {
                            Circle()
                                .fill(LedgerColors.attention)
                                .frame(width: 8, height: 8)
                                .offset(x: 3, y: -3)
                                .accessibilityHidden(true)
                        }
                    }
                Text("Google Sheet")
                    .font(AppFont.labelStrong)
            }
        }
        .accessibilityLabel("Google Sheet")
        .accessibilityValue(isFailed ? "Lỗi đồng bộ" : "")
    }

    private func resolvedStart(
        earliestStart: Date,
        currentStart: Date,
        calendar: Calendar
    ) -> Date {
        guard let periodStart else { return currentStart }
        let normalized = Report.start(of: period, containing: periodStart, calendar: calendar)
        if normalized >= currentStart { return currentStart }
        if normalized < earliestStart { return earliestStart }
        return normalized
    }

    private func selectPeriod(_ newPeriod: ReportPeriod, from effectiveStart: Date, calendar: Calendar) {
        guard newPeriod != period else { return }
        let shownEnd = Report.shift(effectiveStart, by: 1, period: period, calendar: calendar)
        let newCurrentStart = Report.start(of: newPeriod, containing: referenceNow, calendar: calendar)
        let candidate = Report.start(of: newPeriod, containing: effectiveStart, calendar: calendar)
        let candidateEnd = Report.shift(candidate, by: 1, period: newPeriod, calendar: calendar)
        let includesCurrent =
            (effectiveStart <= newCurrentStart && newCurrentStart < shownEnd) ||
            (candidate <= newCurrentStart && newCurrentStart < candidateEnd)
        period = newPeriod
        periodStart = includesCurrent ? nil : candidate
    }

    private func openMonth(_ bucket: ReportBucket, currentMonthStart: Date, calendar: Calendar) {
        let target = Report.start(of: .month, containing: bucket.start, calendar: calendar)
        period = .month
        periodStart = target >= currentMonthStart ? nil : target
    }

    private func buildCategoryRows(
        ledgerItems: [LedgerItem<PersistentIdentifier>],
        from start: Date,
        to end: Date
    ) -> [ReportCategoryRow] {
        var lookup: [String: SpendingCategory] = Dictionary(
            uniqueKeysWithValues: Categories.builtIn.map { ($0.id, $0) }
        )
        for category in outgoingCategories {
            lookup[category.id] = category
        }

        let mapped = Report.outgoingByCategory(ledgerItems, from: start, to: end).map { total -> ReportCategoryRow in
            if let id = total.categoryID, let category = lookup[id] {
                return ReportCategoryRow(
                    categoryID: id,
                    name: category.name,
                    symbol: category.symbol,
                    amount: total.amount,
                    percent: total.percent
                )
            }
            if let id = total.categoryID,
               let fallbackName = snapshots.first(where: { $0.categoryID == id })?.categoryName,
               !fallbackName.isEmpty {
                return ReportCategoryRow(
                    categoryID: id,
                    name: fallbackName,
                    symbol: "tag.fill",
                    amount: total.amount,
                    percent: total.percent
                )
            }
            return ReportCategoryRow(
                categoryID: nil,
                name: "Chưa phân loại",
                symbol: "tag.slash.fill",
                amount: total.amount,
                percent: total.percent
            )
        }

        let named = mapped.filter { $0.categoryID != nil }
            .sorted { $0.amount > $1.amount }
        let uncategorized = mapped.filter { $0.categoryID == nil }
        return named + uncategorized
    }

    @MainActor
    private func reload() {
        referenceNow = Date()
        do {
            snapshots = try NoticeSnapshotQueries.fetchAll(in: context)
            outgoingCategories = (try? EntryStore.categories(.outgoing, in: context)) ?? Categories.builtIn
            pruneNavigationPath()
        } catch {
            errorMessage = "Không đọc được danh sách thông báo."
        }
    }

    @MainActor
    private func deleteNotice(id: PersistentIdentifier) throws {
        try NoticeSnapshotQueries.delete(id: id, in: context)
        snapshots.removeAll { $0.id == id }
        pruneNavigationPath()
    }

    private func pruneNavigationPath() {
        let existingIDs = Set(snapshots.map(\.id))
        navigationPath.removeAll { destination in
            if case .transaction(let snapshot) = destination {
                return !existingIDs.contains(snapshot.id)
            }
            return false
        }
    }

    @MainActor
    private func reprocessNotice(id: PersistentIdentifier) throws {
        try NoticeSnapshotQueries.reprocess(id: id, in: context)
        reload()
    }

    private static func periodTitle(for period: ReportPeriod) -> String {
        switch period {
        case .month: return "Tháng"
        case .quarter: return "Quý"
        case .year: return "Năm"
        }
    }

    private static func initialPeriod() -> ReportPeriod {
        #if DEBUG
        switch DemoScreen.current {
        case .reportQuarter: return .quarter
        case .reportYear: return .year
        default: return .month
        }
        #else
        return .month
        #endif
    }

    #if DEBUG
    @MainActor
    private func applyDemoScreenIfNeeded(scrollProxy: ScrollViewProxy) {
        guard !didApplyDemoScreen, let screen = DemoScreen.current else { return }
        didApplyDemoScreen = true
        switch screen {
        case .report:
            period = .month
        case .reportQuarter:
            period = .quarter
        case .reportYear:
            period = .year
        case .reportCategory:
            period = .month
            pendingScrollToCategory = true
            Task { @MainActor in
                scrollProxy.scrollTo("report-category-card", anchor: .top)
            }
        case .sheetOff, .sheetOn:
            showingSheetSync = true
        default:
            break
        }
    }
    #endif
}

private struct ReportPeriodRow: View {
    let title: String
    let period: ReportPeriod
    let canGoPrevious: Bool
    let canGoNext: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onPrevious) {
                Image(systemName: "chevron.left")
                    .font(AppFont.strong)
                    .foregroundStyle(canGoPrevious ? Color.primary : Color.secondary.opacity(0.35))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canGoPrevious)
            .accessibilityLabel(previousLabel)

            Text(verbatim: title)
                .font(AppFont.strong)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)

            Button(action: onNext) {
                Image(systemName: "chevron.right")
                    .font(AppFont.strong)
                    .foregroundStyle(canGoNext ? Color.primary : Color.secondary.opacity(0.35))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
            .accessibilityLabel(nextLabel)
        }
        .padding(.vertical, -4)
    }

    private var previousLabel: String {
        switch period {
        case .month: return "Tháng trước"
        case .quarter: return "Quý trước"
        case .year: return "Năm trước"
        }
    }

    private var nextLabel: String {
        switch period {
        case .month: return "Tháng sau"
        case .quarter: return "Quý sau"
        case .year: return "Năm sau"
        }
    }
}

private struct ReportPocketCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let report: CashFlowReport
    let period: ReportPeriod
    let effectiveStart: Date
    let previousStart: Date
    let isRunningPeriod: Bool
    let calendar: Calendar

    var body: some View {
        PocketContainer(showsShadow: false, horizontalPadding: 20, verticalPadding: 22) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Chênh lệch")
                            .font(AppFont.labelMedium)
                            .foregroundStyle(LedgerColors.pocketSecondary)

                        AmountText(value: LedgerFormat.netAmount(report.net))
                            .font(AppFont.hero)
                            .foregroundStyle(LedgerColors.onPocket)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: report.net)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)

                    PrivacyEyeButton()
                        .padding(.top, -8)
                        .padding(.trailing, -10)
                }

                flowFigures
                    .padding(.top, 18)

                if let previousOutgoing = report.previousOutgoing {
                    let comparison = LedgerFormat.spendingComparison(
                        outgoing: report.outgoing,
                        previousOutgoing: previousOutgoing,
                        previousStart: previousStart,
                        currentStart: effectiveStart,
                        period: period,
                        isRunningPeriod: isRunningPeriod,
                        calendar: calendar
                    )
                    Text(verbatim: comparison)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.pocketSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 14)
                        .accessibilityLabel(LedgerFormat.spoken(comparison))
                }
            }
        }
    }

    @ViewBuilder
    private var flowFigures: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                incomingColumn
                outgoingColumn
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    incomingColumn
                    Spacer(minLength: 12)
                    outgoingColumn
                }
                VStack(alignment: .leading, spacing: 12) {
                    incomingColumn
                    outgoingColumn
                }
            }
        }
    }

    private var incomingColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tiền vào")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.displayAmount(report.incoming))
                .font(AppFont.strong)
                .foregroundStyle(report.incoming > 0 ? LedgerColors.pocketMoneyIn : LedgerColors.pocketSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var outgoingColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tiền ra")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.displayAmount(report.outgoing))
                .font(AppFont.strong)
                .foregroundStyle(report.outgoing > 0 ? LedgerColors.pocketMoneyOut : LedgerColors.pocketSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ReportTopExpensesCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 32

    let snapshots: [NoticeSnapshot]
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Khoản chi lớn nhất")
                .font(AppFont.labelStrong)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(snapshots.enumerated()), id: \.element.id) { index, snapshot in
                    NavigationLink(value: ReportDestination.transaction(snapshot)) {
                        HStack(spacing: 8) {
                            TransactionRow(snapshot: snapshot, calendar: calendar, showsDate: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(AppFont.labelStrong)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < snapshots.count - 1 {
                        Divider()
                            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 16 : 16 + badgeSize + 12)
                    }
                }
            }
            .background(
                LedgerColors.surface,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
        }
    }
}
