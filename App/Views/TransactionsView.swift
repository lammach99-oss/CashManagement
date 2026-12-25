import CashCore
import SwiftData
import SwiftUI
import UIKit

struct TransactionsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var bigDaySize: CGFloat = 96

    @State private var snapshots: [NoticeSnapshot] = []
    @State private var outgoingCategories: [SpendingCategory] = []
    @State private var incomingCategories: [SpendingCategory] = []
    @State private var gaps: [MissingNotice] = []
    @State private var hasWaiting = false
    @State private var navigationPath: [NoticeSnapshot] = []
    @State private var referenceNow = Date()
    @State private var selectedMonth: Date?
    @State private var selectedDay: Date?
    @State private var showsFullMonth = false
    @State private var query = LedgerQuery()
    @State private var isSearchPresented = false
    @State private var showingGuide = false
    @State private var pendingDeletion: NoticeSnapshot?
    @State private var pendingGapRecord: MissingNotice?
    @State private var errorMessage: String?
    #if DEBUG
    @State private var didApplyDemoScreen = false
    #endif

    var body: some View {
        let calendar = LedgerFormat.calendar
        let availableMonths = Ledger.months(snapshots.map(\.receivedAt), now: referenceNow, calendar: calendar)
        let currentMonth = Ledger.month(of: referenceNow, calendar: calendar)
        let effectiveMonth = resolvedMonth(
            selected: selectedMonth,
            availableMonths: availableMonths,
            fallback: currentMonth
        )
        let monthSelection = Binding<Date>(
            get: { effectiveMonth },
            set: { month in
                selectMonth(month, currentMonth: currentMonth)
            }
        )

        NavigationStack(path: $navigationPath) {
            rootContent(
                calendar: calendar,
                availableMonths: availableMonths,
                effectiveMonth: effectiveMonth,
                currentMonth: currentMonth
            )
            .navigationTitle(snapshots.isEmpty ? "Giao dịch" : "")
            .navigationBarTitleDisplayMode(snapshots.isEmpty ? .large : .inline)
            .toolbar {
                if !snapshots.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Picker("Chọn tháng", selection: monthSelection) {
                                ForEach(availableMonths, id: \.self) { month in
                                    Text(LedgerFormat.monthTitle(month, calendar: calendar))
                                        .tag(month)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(LedgerFormat.monthTitle(effectiveMonth, calendar: calendar))
                                    .font(.system(.title2, design: .default).weight(.bold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                Image(systemName: "chevron.down")
                                    .font(AppFont.labelStrong)
                            }
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .accessibilityLabel("Chọn tháng")
                        .accessibilityValue(LedgerFormat.monthTitle(effectiveMonth, calendar: calendar))
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !snapshots.isEmpty {
                        Button {
                            isSearchPresented.toggle()
                            if !isSearchPresented {
                                query.text = ""
                            }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .symbolVariant(.none)
                        }
                        .accessibilityLabel("Tìm kiếm")
                    }

                    Menu {
                        if !snapshots.isEmpty {
                            Picker("Bộ lọc", selection: $query.kind) {
                                Text("Tất cả").tag(LedgerQuery.Kind.all)
                                Text("Tiền ra").tag(LedgerQuery.Kind.outgoing)
                                Text("Tiền vào").tag(LedgerQuery.Kind.incoming)
                                Text("Cần xem lại").tag(LedgerQuery.Kind.needsAttention)
                            }

                            Menu("Danh mục") {
                                categoryMenuButton("Tất cả danh mục", target: .any)
                                categoryMenuButton("Chưa phân loại", target: .uncategorized)
                                if !outgoingCategories.isEmpty {
                                    Section("Tiền ra") {
                                        ForEach(outgoingCategories) { category in
                                            categoryMenuButton(category.name, target: .id(category.id))
                                        }
                                    }
                                }
                                if !incomingCategories.isEmpty {
                                    Section("Tiền vào") {
                                        ForEach(incomingCategories) { category in
                                            categoryMenuButton(category.name, target: .id(category.id))
                                        }
                                    }
                                }
                            }
                            Divider()
                        }

                        Button {
                            showingGuide = true
                        } label: {
                            Label("Cách kết nối ngân hàng", systemImage: "link")
                        }
                    } label: {
                        Image(systemName: hasActiveFilter
                              ? "line.3.horizontal.decrease.circle.fill"
                              : "line.3.horizontal.decrease")
                    }
                    .accessibilityLabel("Bộ lọc và tùy chọn")
                    .accessibilityValue(activeFilterSummary ?? "")
                }
            }
            .navigationDestination(for: NoticeSnapshot.self) { initial in
                TransactionDetailView(
                    initialSnapshot: initial,
                    calendar: calendar,
                    onReprocess: reprocessNotice,
                    onDelete: deleteNotice
                )
            }
            .sheet(isPresented: $showingGuide) {
                SetupGuideSheet()
            }
            .confirmationDialog(
                pendingDeletion?.isManual == true ? "Xóa giao dịch này?" : "Xóa thông báo này?",
                isPresented: hasDeletion,
                titleVisibility: .visible,
                presenting: pendingDeletion
            ) { target in
                Button(target.isManual ? "Xóa giao dịch" : "Xóa thông báo", role: .destructive) {
                    do {
                        try deleteNotice(id: target.id)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: { target in
                if target.isManual {
                    Text(SheetSync.shared.status != .disconnected
                         ? "Giao dịch này sẽ bị xóa khỏi iPhone và cập nhật trong Google Sheet."
                         : "Giao dịch này sẽ bị xóa khỏi iPhone.")
                } else {
                    Text(SheetSync.shared.status != .disconnected
                         ? "Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi iPhone và cập nhật trong Google Sheet."
                         : "Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi iPhone.")
                }
            }
            .confirmationDialog(
                "Ghi nhận giao dịch thiếu?",
                isPresented: hasGapRecord,
                titleVisibility: .visible,
                presenting: pendingGapRecord
            ) { gap in
                Button("Ghi nhận") {
                    recordMissingNotice(gap)
                }
                Button("Hủy", role: .cancel) {}
            } message: { gap in
                let directionLabel = gap.difference < 0 ? "tiền ra" : "tiền vào"
                let amountLabel = CreditFormat.magnitude(gap.difference)
                Text("Thêm một giao dịch \(directionLabel) \(amountLabel) vào lịch sử. Số dư thẻ không đổi vì số dư ngân hàng đã đúng.")
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onLedgerRefresh {
            reload()
            #if DEBUG
            applyDemoScreenIfNeeded()
            #endif
        }
    }

    @ViewBuilder
    private func rootContent(
        calendar: Calendar,
        availableMonths: [Date],
        effectiveMonth: Date,
        currentMonth: Date
    ) -> some View {
        if snapshots.isEmpty {
            if hasWaiting {
                List {
                    WaitingSection()
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(LedgerColors.canvas)
                .clearsBottomBar()
            } else if errorMessage == nil {
                ContentUnavailableView {
                    Label("Chưa có giao dịch", systemImage: "list.bullet.rectangle.portrait")
                } description: {
                    Text("Kết nối thông báo ngân hàng một lần, các giao dịch sau đó sẽ tự xuất hiện ở đây.")
                } actions: {
                    Button {
                        QuickEntryRouter.shared.openNew()
                    } label: {
                        Text("Nhập giao dịch")
                            .foregroundStyle(LedgerColors.onAccent)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        showingGuide = true
                    } label: {
                        Text("Xem cách kết nối")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LedgerColors.canvas.ignoresSafeArea())
            } else {
                LedgerColors.canvas.ignoresSafeArea()
            }
        } else {
            transactionsList(
                calendar: calendar,
                availableMonths: availableMonths,
                effectiveMonth: effectiveMonth,
                currentMonth: currentMonth
            )
            .searchable(
                text: $query.text,
                isPresented: $isSearchPresented,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: LedgerFormat.hidesAmounts ? "Tìm nội dung" : "Tìm nội dung hoặc số tiền"
            )
        }
    }

    private func transactionsList(
        calendar: Calendar,
        availableMonths: [Date],
        effectiveMonth: Date,
        currentMonth: Date
    ) -> some View {
        let isSearching = query.isSearching
        let showsCalendar = !query.isActive

        let monthSnapshots = snapshots.filter {
            Ledger.month(of: $0.receivedAt, calendar: calendar) == effectiveMonth
        }
        let monthItems = monthSnapshots.map(\.ledgerItem)
        let grid = MonthGrid.make(monthItems, month: effectiveMonth, now: referenceNow, calendar: calendar)
        let summary = grid.summary
        let effectiveDay = resolvedDay(selected: selectedDay, in: grid)
        let selectedCell = grid.cell(for: effectiveDay)

        let monthIndex = availableMonths.firstIndex(of: effectiveMonth)
        let canSwipePrevious = monthIndex.map { $0 + 1 < availableMonths.count } ?? false
        let canSwipeNext = monthIndex.map { $0 > 0 } ?? false

        let visibleSnapshots: [NoticeSnapshot]
        if query.isActive {
            let hidden = LedgerFormat.hidesAmounts
            let candidates = isSearching ? snapshots : monthSnapshots
            visibleSnapshots = candidates.filter { query.matches($0, hidingAmounts: hidden) }
        } else if showsFullMonth {
            visibleSnapshots = monthSnapshots
        } else {
            visibleSnapshots = monthSnapshots.filter {
                calendar.startOfDay(for: $0.receivedAt) == effectiveDay
            }
        }

        let monthGaps = gaps.filter {
            Ledger.month(of: $0.date, calendar: calendar) == effectiveMonth
        }
        let dayGaps = monthGaps.filter {
            calendar.startOfDay(for: $0.date) == effectiveDay
        }
        let dayRows = interleavedRows(entries: visibleSnapshots, gaps: dayGaps)

        let groupedDays = Ledger.days(visibleSnapshots.map(\.ledgerItem), calendar: calendar)
        let snapshotsByID = Dictionary(uniqueKeysWithValues: visibleSnapshots.map { ($0.id, $0) })
        let fullMonthSections = showsCalendar && showsFullMonth
            ? buildDaySections(groupedDays: groupedDays, snapshotsByID: snapshotsByID, gaps: monthGaps, calendar: calendar)
            : []
        let filteredSections = !showsCalendar
            ? buildDaySections(groupedDays: groupedDays, snapshotsByID: snapshotsByID, gaps: [], calendar: calendar)
            : []

        return List {
            if showsCalendar {
                WaitingSection()

                Section {
                    dayHeroSection(
                        day: effectiveDay,
                        cell: selectedCell,
                        summary: summary,
                        calendar: calendar
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)

                    CalendarMonthView(
                        grid: grid,
                        selectedDay: effectiveDay,
                        calendar: calendar,
                        canSwipePrevious: canSwipePrevious,
                        canSwipeNext: canSwipeNext,
                        onSelectDay: { day in
                            selectedDay = day
                            showsFullMonth = false
                        },
                        onSwipePrevious: {
                            guard let idx = monthIndex, idx + 1 < availableMonths.count else { return }
                            selectMonth(availableMonths[idx + 1], currentMonth: currentMonth)
                        },
                        onSwipeNext: {
                            guard let idx = monthIndex, idx > 0 else { return }
                            selectMonth(availableMonths[idx - 1], currentMonth: currentMonth)
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 12, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)

                    if summary.reviewCount > 0 {
                        Button {
                            query.kind = .needsAttention
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.circle")
                                    .symbolVariant(.none)
                                    .accessibilityHidden(true)
                                Text(verbatim: "\(summary.reviewCount) thông báo cần xem lại")
                                    .font(AppFont.labelMedium)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                                    .font(AppFont.caption)
                                    .accessibilityHidden(true)
                            }
                            .foregroundStyle(LedgerColors.attention)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .listRowSeparatorTint(LedgerColors.separator)
                        .listRowBackground(LedgerColors.canvas)
                    }

                    if let footer = LedgerFormat.exclusionFooter(
                        reviewCount: 0,
                        duplicateCount: summary.duplicateCount
                    ) {
                        Text(verbatim: footer)
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(LedgerColors.canvas)
                    }

                    listModeHeader(count: visibleSnapshots.count)
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 4, trailing: 20))
                        .listRowSeparator(.hidden)
                        .listRowBackground(LedgerColors.canvas)

                    if !showsFullMonth {
                        if dayRows.isEmpty {
                            Text("Chưa có giao dịch trong ngày này.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .padding(.vertical, 12)
                                .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))
                                .listRowSeparator(.hidden)
                                .listRowBackground(LedgerColors.canvas)
                        } else {
                            ForEach(dayRows) { row in
                                dayListRowView(row, calendar: calendar)
                            }
                        }
                    }
                }
                .listSectionSeparator(.hidden)

                if showsFullMonth {
                    groupedTransactionSections(
                        daySections: fullMonthSections,
                        calendar: calendar
                    )
                }
            } else {
                if let summaryText = activeFilterSummary {
                    activeFilterRow(summary: summaryText)
                }

                if filteredSections.isEmpty && (!isSearching || hasActiveFilter) {
                    emptyFilterRow
                } else {
                    groupedTransactionSections(
                        daySections: filteredSections,
                        calendar: calendar
                    )
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .clearsBottomBar()
        .overlay {
            if isSearching && !hasActiveFilter && filteredSections.isEmpty {
                ContentUnavailableView.search(text: query.text)
            }
        }
    }

    @ViewBuilder
    private func dayHeroSection(
        day: Date,
        cell: CalendarDayCell?,
        summary: PeriodTotals,
        calendar: Calendar
    ) -> some View {
        let dayNumber = calendar.component(.day, from: day)
        let weekday = LedgerFormat.weekdayName(day, calendar: calendar)
        let dayOutgoing = cell?.outgoing ?? 0
        let dayIncoming = cell?.incoming ?? 0
        // Refunds can bring a day's spending back to zero.
        let quietDayText = (cell?.itemCount ?? 0) == 0 ? "Không có giao dịch"
            : snapshots.contains(where: { $0.isCounted && calendar.isDate($0.receivedAt, inSameDayAs: day) })
            ? "Đã hoàn đủ tiền" : "Không tính vào thu chi"
        let clampedBigDay = min(bigDaySize, 112)

        let numberView = Text(verbatim: "\(dayNumber)")
            .font(.system(size: clampedBigDay, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)

        let detailsView = VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: weekday)
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)

            if dayOutgoing > 0 {
                Text(verbatim: "Ra \(LedgerFormat.displayPlainAmount(dayOutgoing))")
                    .font(AppFont.labelMedium)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.moneyOut)
            }
            if dayIncoming > 0 {
                Text(verbatim: "Vào \(LedgerFormat.displayPlainAmount(dayIncoming))")
                    .font(AppFont.labelMedium)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.moneyIn)
            }
            if dayOutgoing == 0 && dayIncoming == 0 {
                Text(verbatim: quietDayText)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }

            Text(verbatim: "Cả tháng ra \(LedgerFormat.displayPlainAmount(summary.outgoing)), vào \(LedgerFormat.displayPlainAmount(summary.incoming))")
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    numberView
                    detailsView
                }
            } else {
                HStack(alignment: .center, spacing: 16) {
                    numberView
                    detailsView
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dayHeroVoiceOverLabel(
            day: day,
            weekday: weekday,
            dayOutgoing: dayOutgoing,
            dayIncoming: dayIncoming,
            quietDayText: quietDayText,
            summary: summary,
            calendar: calendar
        ))
    }

    private func listModeHeader(count: Int) -> some View {
        let countLabel = "\(count) giao dịch"
        let toggleLabel = showsFullMonth ? "Xem theo ngày" : "Xem cả tháng"

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: countLabel)
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)

                    Button(toggleLabel) {
                        showsFullMonth.toggle()
                    }
                    .font(AppFont.labelMedium)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44, alignment: .leading)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: countLabel)
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)

                    Spacer(minLength: 8)

                    Button(toggleLabel) {
                        showsFullMonth.toggle()
                    }
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .buttonStyle(.plain)
                    .frame(minHeight: 44, alignment: .trailing)
                }
            }
        }
    }

    @ViewBuilder
    private func groupedTransactionSections(
        daySections: [DaySectionData],
        calendar: Calendar
    ) -> some View {
        ForEach(daySections) { section in
            Section {
                ForEach(section.rows) { row in
                    dayListRowView(row, calendar: calendar)
                }
            } header: {
                let headerTitle = LedgerFormat.dayHeader(section.day, now: referenceNow, calendar: calendar)
                let dayTotal = section.net.map { LedgerFormat.netPlainAmount($0, showPlus: true) }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: headerTitle)
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(.primary)
                        .textCase(nil)
                    Spacer(minLength: 8)
                    if let dayTotal {
                        Text(verbatim: dayTotal)
                            .font(AppFont.label)
                            .monospacedDigit()
                            .foregroundStyle(LedgerColors.secondaryText)
                            .accessibilityLabel(LedgerFormat.spoken(dayTotal))
                    }
                }
                .padding(.vertical, 2)
            }
            .listSectionSeparator(.hidden)
        }
    }

    @ViewBuilder
    private func dayListRowView(_ row: DayListRow, calendar: Calendar) -> some View {
        switch row {
        case .entry(let snapshot):
            transactionLinkRow(snapshot: snapshot, calendar: calendar)
        case .gap(let gap):
            MissingNoticeRow(
                gap: gap,
                onRecord: { pendingGapRecord = gap },
                onIgnore: { ignoreMissingNotice(gap) }
            )
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    private func categoryMenuButton(_ title: String, target: LedgerQuery.Category) -> some View {
        Button {
            query.category = target
        } label: {
            if query.category == target {
                Label(title, systemImage: "checkmark")
            } else {
                Text(verbatim: title)
            }
        }
    }

    @ViewBuilder
    private func activeFilterRow(summary: String) -> some View {
        let labelText = "Đang xem: \(summary)"
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: labelText)
                        .font(AppFont.labelMedium)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Bỏ lọc") {
                        clearFilters()
                    }
                    .font(AppFont.labelMedium)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                }
            } else {
                HStack(spacing: 8) {
                    Text(verbatim: labelText)
                        .font(AppFont.labelMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("Bỏ lọc") {
                        clearFilters()
                    }
                    .font(AppFont.labelMedium)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
        .listRowSeparator(.hidden)
        .listRowBackground(LedgerColors.canvas)
    }

    private var emptyFilterRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Không có giao dịch nào phù hợp với bộ lọc này.")
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Button("Bỏ lọc") {
                clearFilters()
            }
            .font(AppFont.strong)
            .foregroundStyle(.primary)
            .buttonStyle(.plain)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
        }
        .padding(.vertical, 12)
        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))
        .listRowSeparator(.hidden)
        .listRowBackground(LedgerColors.canvas)
    }

    private func transactionLinkRow(snapshot: NoticeSnapshot, calendar: Calendar) -> some View {
        NavigationLink(value: snapshot) {
            TransactionRow(snapshot: snapshot, calendar: calendar)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Xóa") {
                pendingDeletion = snapshot
            }
            .tint(LedgerColors.destructive)
        }
        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }

    private func dayHeroVoiceOverLabel(
        day: Date,
        weekday: String,
        dayOutgoing: Int64,
        dayIncoming: Int64,
        quietDayText: String,
        summary: PeriodTotals,
        calendar: Calendar
    ) -> String {
        var parts = ["\(weekday), ngày \(LedgerFormat.shortDate(day, calendar: calendar))"]
        if dayOutgoing > 0 {
            parts.append("tiền ra \(LedgerFormat.displayAmount(dayOutgoing))")
        }
        if dayIncoming > 0 {
            parts.append("tiền vào \(LedgerFormat.displayAmount(dayIncoming))")
        }
        if dayOutgoing == 0 && dayIncoming == 0 {
            parts.append(quietDayText.lowercased())
        }
        parts.append("cả tháng tiền ra \(LedgerFormat.displayAmount(summary.outgoing)), tiền vào \(LedgerFormat.displayAmount(summary.incoming))")
        return LedgerFormat.spoken(parts.joined(separator: ", "))
    }

    private var hasActiveFilter: Bool {
        query.kind != .all || query.category != .any
    }

    private var activeCategoryTitle: String? {
        switch query.category {
        case .any:
            return nil
        case .uncategorized:
            return "Chưa phân loại"
        case .id(let id):
            return outgoingCategories.first(where: { $0.id == id })?.name
                ?? incomingCategories.first(where: { $0.id == id })?.name
        }
    }

    private var activeFilterSummary: String? {
        var parts: [String] = []
        if query.kind != .all {
            parts.append(filterMenuTitle(query.kind))
        }
        if let categoryTitle = activeCategoryTitle {
            parts.append(categoryTitle)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func clearFilters() {
        query.kind = .all
        query.category = .any
    }

    private func interleavedRows(entries: [NoticeSnapshot], gaps: [MissingNotice]) -> [DayListRow] {
        let combined = entries.map(DayListRow.entry) + gaps.map(DayListRow.gap)
        return combined.sorted { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            if lhs.sortRank != rhs.sortRank {
                return lhs.sortRank < rhs.sortRank
            }
            if case let (.gap(a), .gap(b)) = (lhs, rhs) {
                return a.id < b.id
            }
            return false
        }
    }

    private func buildDaySections(
        groupedDays: [LedgerDay<PersistentIdentifier>],
        snapshotsByID: [PersistentIdentifier: NoticeSnapshot],
        gaps: [MissingNotice],
        calendar: Calendar
    ) -> [DaySectionData] {
        let gapsByDay = Dictionary(grouping: gaps) { calendar.startOfDay(for: $0.date) }
        var sectionsByDay: [Date: DaySectionData] = [:]
        for group in groupedDays {
            let entries = group.ids.compactMap { snapshotsByID[$0] }
            let dayGaps = gapsByDay[group.day] ?? []
            sectionsByDay[group.day] = DaySectionData(
                day: group.day,
                rows: interleavedRows(entries: entries, gaps: dayGaps),
                net: group.net
            )
        }
        for (day, dayGaps) in gapsByDay where sectionsByDay[day] == nil {
            sectionsByDay[day] = DaySectionData(
                day: day,
                rows: interleavedRows(entries: [], gaps: dayGaps),
                net: nil
            )
        }
        return sectionsByDay.values.sorted { $0.day > $1.day }
    }

    private func filterMenuTitle(_ filter: LedgerQuery.Kind) -> String {
        switch filter {
        case .all: return "Tất cả"
        case .outgoing: return "Tiền ra"
        case .incoming: return "Tiền vào"
        case .needsAttention: return "Cần xem lại"
        }
    }

    private func selectMonth(_ month: Date, currentMonth: Date) {
        let update = {
            selectedMonth = month == currentMonth ? nil : month
            selectedDay = nil
        }
        if reduceMotion {
            update()
        } else {
            withAnimation(.easeInOut(duration: 0.18)) {
                update()
            }
        }
    }

    private func resolvedMonth(selected: Date?, availableMonths: [Date], fallback: Date) -> Date {
        if let selected, availableMonths.contains(selected) {
            return selected
        }
        if availableMonths.contains(fallback) {
            return fallback
        }
        return availableMonths.first ?? fallback
    }

    private func resolvedDay(selected: Date?, in grid: MonthGrid) -> Date {
        if let selected, let cell = grid.cell(for: selected), cell.isSelectable {
            return cell.date
        }
        return grid.defaultSelectedDay
    }

    private var hasDeletion: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    private var hasGapRecord: Binding<Bool> {
        Binding(
            get: { pendingGapRecord != nil },
            set: { if !$0 { pendingGapRecord = nil } }
        )
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    @MainActor
    private func reload() {
        referenceNow = Date()
        do {
            snapshots = try NoticeSnapshotQueries.fetchAll(in: context)
            outgoingCategories = try EntryStore.categories(.outgoing, in: context)
            incomingCategories = try EntryStore.categories(.incoming, in: context)
            gaps = try MissingNoticeStore.gaps(in: context)
            hasWaiting = try !RecurringStore.waiting(in: context).isEmpty
            if case .id(let id) = query.category,
               !outgoingCategories.contains(where: { $0.id == id }),
               !incomingCategories.contains(where: { $0.id == id }) {
                query.category = .any
            }
            pruneNavigationPath()
            resetSelectionIfEmpty()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func recordMissingNotice(_ gap: MissingNotice) {
        do {
            let newID = try MissingNoticeStore.record(gap, in: context)
            if let record = try NoticeSnapshotQueries.fetchRecord(id: newID, in: context) {
                navigationPath.append(NoticeSnapshot(record))
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func ignoreMissingNotice(_ gap: MissingNotice) {
        do {
            try MissingNoticeStore.ignore(gap, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteNotice(id: PersistentIdentifier) throws {
        try NoticeSnapshotQueries.delete(id: id, in: context)
    }

    private func pruneNavigationPath() {
        let existingIDs = Set(snapshots.map(\.id))
        navigationPath.removeAll { !existingIDs.contains($0.id) }
    }

    private func resetSelectionIfEmpty() {
        guard snapshots.isEmpty else { return }
        selectedMonth = nil
        selectedDay = nil
        showsFullMonth = false
        query = LedgerQuery()
        isSearchPresented = false
    }

    @MainActor
    private func reprocessNotice(id: PersistentIdentifier) throws {
        try NoticeSnapshotQueries.reprocess(id: id, in: context)
    }

    #if DEBUG
    @MainActor
    private func applyDemoScreenIfNeeded() {
        guard !didApplyDemoScreen, let screen = DemoScreen.current else { return }
        didApplyDemoScreen = true
        switch screen {
        case .guide:
            showingGuide = true
        case .detail:
            if let target = snapshots.first(where: {
                $0.processed && $0.reviewReason == nil && !$0.possibleDuplicate
                    && $0.direction == .outgoing && $0.amount != nil
            }) {
                navigationPath = [target]
            }
        case .review:
            if let target = snapshots.first(where: { $0.reviewReason != nil }) {
                navigationPath = [target]
            }
        case .duplicate:
            if let target = snapshots.first(where: { $0.possibleDuplicate }) {
                navigationPath = [target]
            }
        case .detailManual:
            if let target = snapshots.first(where: { $0.isManual }) {
                navigationPath = [target]
            }
        case .quickEntry:
            QuickEntryRouter.shared.openDemoExample()
        case .quickCalc:
            QuickEntryRouter.shared.openDemoCalc()
        case .entrySaved:
            if let target = snapshots.first(where: { $0.isManual }) {
                QuickEntryRouter.shared.showDemoSavedToast(
                    noticeID: target.id,
                    snapshot: target,
                    categoryName: target.categoryName
                )
            }
        case .quickReview:
            if let target = snapshots.first(where: { $0.needsReview }) {
                QuickEntryRouter.shared.openReview(target)
            }
        case .missingNotice:
            if let firstGap = gaps.first {
                let calendar = LedgerFormat.calendar
                let gapMonth = Ledger.month(of: firstGap.date, calendar: calendar)
                let currentMonth = Ledger.month(of: referenceNow, calendar: calendar)
                selectedMonth = gapMonth == currentMonth ? nil : gapMonth
                selectedDay = calendar.startOfDay(for: firstGap.date)
            }
        case .move:
            QuickEntryRouter.shared.openDemoMove()
        case .categoryFilter:
            query.category = .id("an-uong")
        default:
            break
        }
    }
    #endif
}

private enum DayListRow: Identifiable {
    case entry(NoticeSnapshot)
    case gap(MissingNotice)

    var id: AnyHashable {
        switch self {
        case .entry(let snapshot): return AnyHashable(snapshot.id)
        case .gap(let gap): return AnyHashable("gap:\(gap.id)")
        }
    }

    var date: Date {
        switch self {
        case .entry(let snapshot): return snapshot.receivedAt
        case .gap(let gap): return gap.date
        }
    }

    var sortRank: Int {
        switch self {
        case .entry: return 0
        case .gap: return 1
        }
    }
}

private struct DaySectionData: Identifiable {
    let day: Date
    let rows: [DayListRow]
    let net: Int64?

    var id: Date { day }
}

private struct MissingNoticeRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let gap: MissingNotice
    let onRecord: () -> Void
    let onIgnore: () -> Void

    private var titleText: String {
        "Có thể thiếu giao dịch, lệch \(CreditFormat.plainMagnitude(gap.difference))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: titleText)
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(LedgerFormat.spoken(titleText))

            actionButtons
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var actionButtons: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                recordButton
                ignoreButton
            }
        } else {
            HStack(spacing: 20) {
                recordButton
                ignoreButton
                Spacer(minLength: 0)
            }
        }
    }

    private var recordButton: some View {
        Button(action: onRecord) {
            Text("Ghi nhận")
                .font(AppFont.labelStrong)
                .foregroundStyle(.primary)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(LedgerFormat.spoken("Ghi nhận, \(titleText)"))
    }

    private var ignoreButton: some View {
        Button(action: onIgnore) {
            Text("Bỏ qua")
                .font(AppFont.labelMedium)
                .foregroundStyle(LedgerColors.secondaryText)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(LedgerFormat.spoken("Bỏ qua, \(titleText)"))
    }
}
