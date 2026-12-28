import CashCore
import SwiftData
import SwiftUI
import UIKit

struct ReportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let openCurrentMonthToken: Int
    let isSelected: Bool

    @State private var snapshots: [NoticeSnapshot] = []
    @State private var outgoingCategories: [SpendingCategory] = []
    @State private var budgets: [BudgetSnapshot] = []
    @State private var navigationPath: [ReportDestination] = []
    @State private var showingBudgets = false
    @State private var budgetFormTarget: BudgetFormTarget?
    @State private var referenceNow = Date()
    @State private var period: ReportPeriod = Self.initialPeriod()
    @State private var periodStart: Date?
    @State private var routedMonth: Date?
    @State private var handledOpenCurrentMonthToken = 0
    @State private var showingSheetSync = false
    @State private var errorMessage: String?
    @State private var didLoad = false
    #if DEBUG
    @State private var didApplyDemoScreen = false
    @State private var pendingScrollToCategory = false
    @State private var pendingScrollToBudgets = false
    @State private var didApplyBudgetFormDemo = false
    #endif

    init(openCurrentMonthToken: Int = 0, isSelected: Bool = true) {
        self.openCurrentMonthToken = openCurrentMonthToken
        self.isSelected = isSelected
    }

    private var sheetSync: SheetSync { SheetSync.shared }
    private var privacy: Privacy { Privacy.shared }
    private var reminders: Reminders { Reminders.shared }
    private var lock: AppLock { AppLock.shared }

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
        let dataEarliestStart = oldestDate.map {
            min(Report.start(of: period, containing: $0, calendar: calendar), currentStart)
        } ?? currentStart
        let earliestStart = routedMonth.map {
            min(dataEarliestStart, Report.start(of: .month, containing: $0, calendar: calendar))
        } ?? dataEarliestStart
        let effectiveStart = resolvedStart(
            earliestStart: earliestStart,
            currentStart: currentStart,
            calendar: calendar
        )
        let report = PeriodFigures(snapshots.map(\.ledgerItem), period: period, start: effectiveStart, calendar: calendar)
        let snapshotsByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) })
        let categoryRows = buildCategoryRows(report.categories)
        let periodTitle = LedgerFormat.periodTitle(effectiveStart, period: period, calendar: calendar)
        let topExpenses = report.largestOutgoing(limit: 5).compactMap { snapshotsByID[$0] }
        let currentMonthStart = Report.start(of: .month, containing: referenceNow, calendar: calendar)
        let earliestMonthStart = oldestDate.map {
            min(Report.start(of: .month, containing: $0, calendar: calendar), currentMonthStart)
        } ?? currentMonthStart
        let displayedMonthStart: Date? = period == .month ? effectiveStart : nil
        let isCurrentMonth = period == .month && effectiveStart == currentMonthStart
        let periodBinding = Binding<ReportPeriod>(
            get: { period },
            set: { newPeriod in
                selectPeriod(newPeriod, from: effectiveStart, calendar: calendar)
            }
        )

        NavigationStack(path: $navigationPath) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Picker("Kỳ báo cáo", selection: periodBinding) {
                            ForEach(ReportPeriod.allCases, id: \.self) { option in
                                Text(Self.periodTitle(for: option)).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        VStack(alignment: .leading, spacing: 6) {
                            ReportPeriodRow(
                                title: periodTitle,
                                period: period,
                                canGoPrevious: effectiveStart > earliestStart,
                                canGoNext: effectiveStart < currentStart,
                                onPrevious: {
                                    routedMonth = nil
                                    let previous = Report.shift(effectiveStart, by: -1, period: period, calendar: calendar)
                                    periodStart = max(previous, earliestStart)
                                },
                                onNext: {
                                    routedMonth = nil
                                    let next = Report.shift(effectiveStart, by: 1, period: period, calendar: calendar)
                                    periodStart = next >= currentStart ? nil : next
                                }
                            )

                            heroSpendingSummary(report: report, calendar: calendar)
                        }

                        if report.totals.hasCountedItems {
                            VStack(alignment: .leading, spacing: 14) {
                                ReportChartCard(
                                    buckets: report.chartBuckets,
                                    period: period,
                                    calendar: calendar,
                                    today: isCurrentMonth ? calendar.component(.day, from: referenceNow) : nil,
                                    chartKey: "\(period.rawValue)-\(effectiveStart.timeIntervalSinceReferenceDate)"
                                )

                                ReportFlowColumns(
                                    incoming: report.totals.incoming,
                                    net: report.totals.net
                                )
                            }

                            if period == .month {
                                budgetSectionView(isCurrentMonth: isCurrentMonth, scrollProxy: scrollProxy)
                            }

                            if !categoryRows.isEmpty {
                                ReportCategoryCard(
                                    rows: categoryRows,
                                    period: period,
                                    hasRefunds: report.totals.refunds > 0,
                                    periodTitle: periodTitle,
                                    start: report.start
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
                                ReportTopExpensesSection(
                                    snapshots: topExpenses,
                                    calendar: calendar
                                )
                            }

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
                        } else {
                            Text(snapshots.contains { $0.receivedAt >= report.start && $0.receivedAt < report.end }
                                 ? "Không có thu chi được tính trong kỳ này."
                                 : "Không có giao dịch trong kỳ này.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 16)

                            if period == .month {
                                budgetSectionView(isCurrentMonth: isCurrentMonth, scrollProxy: scrollProxy)
                            }
                        }

                        if let footer = LedgerFormat.exclusionFooter(
                            reviewCount: report.totals.reviewCount,
                            duplicateCount: report.totals.duplicateCount
                        ) {
                            Text(footer)
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .readableColumn()
                .clearsBottomBar()
                .refreshableWithSync()
                .onAppear {
                    applyOpenCurrentMonthIfNeeded()
                    handleReminderRoutesIfNeeded()
                    #if DEBUG
                    applyDemoScreenIfNeeded(scrollProxy: scrollProxy)
                    #endif
                }
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Báo cáo")
            .largeTitleOnPhone()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    reportMenuButton
                }
            }
            .navigationDestination(for: ReportDestination.self) { destination in
                switch destination {
                case .transaction(let initial):
                    TransactionDetailView(
                        initialSnapshot: initial,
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
            .navigationDestination(isPresented: $showingBudgets) {
                BudgetsView()
            }
            .sheet(isPresented: $showingSheetSync, onDismiss: handleReminderRoutesIfNeeded) {
                GoogleSheetView()
            }
            .sheet(item: $budgetFormTarget, onDismiss: handleReminderRoutesIfNeeded) { target in
                BudgetFormSheet(target: target)
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onLedgerRefresh { reload() }
        .onChange(of: displayedMonthStart) { _, month in
            reloadBudgets(for: month)
        }
        .onChange(of: openCurrentMonthToken) { _, _ in
            applyOpenCurrentMonthIfNeeded()
        }
        .onChange(of: isSelected) { _, _ in
            handleReminderRoutesIfNeeded()
        }
        .onChange(of: lock.isLocked) { _, _ in
            handleReminderRoutesIfNeeded()
        }
        .onChange(of: reminders.openedRecurring.isEmpty) { _, _ in
            handleReminderRoutesIfNeeded()
        }
        .onChange(of: reminders.openedBudgets) { _, _ in
            handleReminderRoutesIfNeeded()
        }
        .onChange(of: reminders.openedReportMonth) { _, _ in
            handleReminderRoutesIfNeeded()
        }
    }

    private func budgetSectionView(
        isCurrentMonth: Bool,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        BudgetSection(
            budgets: budgets,
            isCurrentMonth: isCurrentMonth,
            onSelect: { snapshot in
                budgetFormTarget = BudgetFormTarget(snapshot: snapshot)
            },
            onManage: {
                showingBudgets = true
            }
        )
        .id("report-budget-section")
        .onAppear {
            #if DEBUG
            if pendingScrollToBudgets {
                pendingScrollToBudgets = false
                Task { @MainActor in
                    scrollProxy.scrollTo("report-budget-section", anchor: .top)
                }
            }
            #endif
        }
        .onChange(of: budgets.count) { _, _ in
            #if DEBUG
            if pendingScrollToBudgets {
                pendingScrollToBudgets = false
                Task { @MainActor in
                    scrollProxy.scrollTo("report-budget-section", anchor: .top)
                }
            }
            #endif
        }
    }

    private func heroSpendingSummary(
        report: PeriodFigures<PersistentIdentifier>,
        calendar: Calendar
    ) -> some View {
        let outgoingText = LedgerFormat.displayAmount(report.totals.outgoing)
        return VStack(alignment: .leading, spacing: 4) {
            AmountText(value: outgoingText, smallerCurrency: true)
                .font(AppFont.hero)
                .foregroundStyle(.primary)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: report.totals.outgoing)
                .accessibilityLabel("Chi tiêu, \(LedgerFormat.spoken(outgoingText))")

            if report.totals.refunds > 0 {
                let refund = "Đã trừ hoàn tiền \(LedgerFormat.displayAmount(report.totals.refunds))"
                Text(verbatim: refund)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(refund))
            }

            if let figures = report.comparison(asOf: referenceNow) {
                let comparison = LedgerFormat.spendingComparison(
                    figures, currentStart: report.start, period: period, calendar: calendar
                )
                Text(verbatim: comparison)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(comparison))
            } else if report.totals.refunds == 0 {
                Text("Chi tiêu")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var reportMenuButton: some View {
        let isFailed: Bool
        if case .failed = sheetSync.status {
            isFailed = true
        } else {
            isFailed = false
        }
        let hides = LedgerFormat.hidesAmounts

        return Menu {
            Button {
                showingSheetSync = true
            } label: {
                Label(
                    isFailed ? "Google Sheet (Lỗi đồng bộ)" : "Google Sheet",
                    systemImage: "tablecells"
                )
            }

            Button {
                #if DEBUG
                if DemoScreen.current != nil { return }
                #endif
                privacy.hidesAmounts.toggle()
            } label: {
                Label(
                    hides ? "Hiện số tiền" : "Che số tiền",
                    systemImage: hides ? "eye" : "eye.slash"
                )
            }
        } label: {
            Image(systemName: "ellipsis")
                .overlay(alignment: .topTrailing) {
                    if isFailed {
                        Circle()
                            .fill(LedgerColors.moneyOut)
                            .frame(width: 7, height: 7)
                            .offset(x: 4, y: -4)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityLabel("Tùy chọn báo cáo")
        .accessibilityValue(isFailed ? "Google Sheet lỗi đồng bộ" : "")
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
        routedMonth = nil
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
        routedMonth = nil
        let target = Report.start(of: .month, containing: bucket.start, calendar: calendar)
        period = .month
        periodStart = target >= currentMonthStart ? nil : target
    }

    private func buildCategoryRows(
        _ totals: [CategoryTotal<PersistentIdentifier>]
    ) -> [ReportCategoryRow] {
        var lookup: [String: SpendingCategory] = Dictionary(
            uniqueKeysWithValues: Categories.builtIn.map { ($0.id, $0) }
        )
        for category in outgoingCategories {
            lookup[category.id] = category
        }

        let mapped = totals.map { total -> ReportCategoryRow in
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
                    symbol: "tag",
                    amount: total.amount,
                    percent: total.percent
                )
            }
            return ReportCategoryRow(
                categoryID: total.categoryID,
                name: "Chưa phân loại",
                symbol: "ellipsis",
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
    private func applyOpenCurrentMonthIfNeeded() {
        guard openCurrentMonthToken != handledOpenCurrentMonthToken else { return }
        handledOpenCurrentMonthToken = openCurrentMonthToken
        referenceNow = Date()
        period = .month
        periodStart = nil
        routedMonth = nil
        showingBudgets = false
        if !navigationPath.isEmpty {
            navigationPath.removeAll()
        }
    }

    @MainActor
    private func handleReminderRoutesIfNeeded() {
        guard isSelected, !lock.isLocked, didLoad, !showingSheetSync,
              budgetFormTarget == nil, reminders.openedRecurring.isEmpty else { return }
        if reminders.openedBudgets {
            reminders.openedBudgets = false
            referenceNow = Date()
            period = .month
            periodStart = nil
            routedMonth = nil
            reloadBudgets(for: Report.start(of: .month, containing: referenceNow, calendar: LedgerFormat.calendar))
            if !navigationPath.isEmpty {
                navigationPath.removeAll()
                Task { @MainActor in
                    showingBudgets = true
                }
            } else {
                showingBudgets = true
            }
            return
        }
        if let targetDate = reminders.openedReportMonth {
            reminders.openedReportMonth = nil
            let calendar = LedgerFormat.calendar
            referenceNow = Date()
            let currentMonthStart = Report.start(of: .month, containing: referenceNow, calendar: calendar)
            let targetMonth = Report.start(of: .month, containing: targetDate, calendar: calendar)
            let resolved = targetMonth >= currentMonthStart ? nil : targetMonth
            period = .month
            periodStart = resolved
            routedMonth = resolved
            showingBudgets = false
            if !navigationPath.isEmpty {
                navigationPath.removeAll()
            }
            reloadBudgets(for: resolved ?? currentMonthStart)
        }
    }

    private func currentDisplayedMonth(calendar: Calendar) -> Date? {
        guard period == .month else { return nil }
        let currentStart = Report.start(of: .month, containing: referenceNow, calendar: calendar)
        let oldestDate = snapshots.map(\.receivedAt).min()
        let dataEarliestStart = oldestDate.map {
            min(Report.start(of: .month, containing: $0, calendar: calendar), currentStart)
        } ?? currentStart
        let earliestStart = routedMonth.map {
            min(dataEarliestStart, Report.start(of: .month, containing: $0, calendar: calendar))
        } ?? dataEarliestStart
        return resolvedStart(earliestStart: earliestStart, currentStart: currentStart, calendar: calendar)
    }

    @MainActor
    private func reloadBudgets(for month: Date?) {
        guard let month else {
            budgets = []
            return
        }
        do {
            budgets = try BudgetStore.load(month: month, in: context)
        } catch {
            budgets = []
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func reload() {
        referenceNow = Date()
        do {
            snapshots = try NoticeSnapshotQueries.fetchAll(in: context)
            outgoingCategories = (try? EntryStore.categories(.outgoing, in: context)) ?? Categories.builtIn
            pruneNavigationPath()
            didLoad = true
        } catch {
            errorMessage = "Không đọc được danh sách thông báo."
        }
        reloadBudgets(for: currentDisplayedMonth(calendar: LedgerFormat.calendar))
        handleReminderRoutesIfNeeded()
        #if DEBUG
        applyBudgetFormDemoIfNeeded()
        #endif
    }

    @MainActor
    private func deleteNotice(id: PersistentIdentifier) throws {
        try NoticeSnapshotQueries.delete(id: id, in: context)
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
            if DemoScreen.variant == .reportPast {
                let calendar = LedgerFormat.calendar
                let start = Report.start(of: .month, containing: referenceNow, calendar: calendar)
                periodStart = Report.shift(start, by: -1, period: .month, calendar: calendar)
            }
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
        case .budgets:
            period = .month
            pendingScrollToBudgets = true
            Task { @MainActor in
                scrollProxy.scrollTo("report-budget-section", anchor: .top)
            }
        case .budgetForm:
            period = .month
            applyBudgetFormDemoIfNeeded()
        case .sheetOff, .sheetOn:
            showingSheetSync = true
        default:
            break
        }
    }

    @MainActor
    private func applyBudgetFormDemoIfNeeded() {
        guard DemoScreen.current == .budgetForm, !didApplyBudgetFormDemo else { return }
        guard let target = budgets.first(where: { $0.category?.id == "an-uong" }) ?? budgets.first else { return }
        didApplyBudgetFormDemo = true
        budgetFormTarget = BudgetFormTarget(snapshot: target)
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
        HStack(spacing: 4) {
            Text(verbatim: title)
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

            Button(action: onPrevious) {
                Image(systemName: "chevron.left")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(canGoPrevious ? LedgerColors.secondaryText : LedgerColors.mutedDay)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canGoPrevious)
            .accessibilityLabel(previousLabel)

            Button(action: onNext) {
                Image(systemName: "chevron.right")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(canGoNext ? LedgerColors.secondaryText : LedgerColors.mutedDay)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
            .accessibilityLabel(nextLabel)
        }
        .padding(.vertical, -8)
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

private struct ReportFlowColumns: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let incoming: Int64
    let net: Int64

    var body: some View {
        VStack(spacing: 0) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    incomingColumn
                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(height: 0.5)
                    netColumn
                }
                .padding(.vertical, 12)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    incomingColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 12)

                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(width: 0.5)

                    netColumn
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

    private var incomingColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Thu nhập")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: LedgerFormat.displayPlainAmount(incoming))
                .font(AppFont.heading)
                .foregroundStyle(incoming > 0 ? LedgerColors.moneyIn : LedgerColors.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private var netColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Còn lại")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: LedgerFormat.netPlainAmount(net))
                .font(AppFont.heading)
                .foregroundStyle(net < 0 ? LedgerColors.moneyOut : .primary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ReportTopExpensesSection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 24

    let snapshots: [NoticeSnapshot]
    let calendar: Calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Khoản lớn nhất")
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                ForEach(Array(snapshots.enumerated()), id: \.element.id) { index, snapshot in
                    NavigationLink(value: ReportDestination.transaction(snapshot)) {
                        HStack(spacing: 8) {
                            TransactionRow(snapshot: snapshot, calendar: calendar, showsDate: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < snapshots.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? 0 : badgeSize + 12)
                    }
                }
            }
        }
    }
}
