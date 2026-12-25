import CashCore
import Combine
import SwiftData
import SwiftUI
import UIKit

struct TransactionsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var bigDaySize: CGFloat = 96

    @State private var snapshots: [NoticeSnapshot] = []
    @State private var navigationPath: [NoticeSnapshot] = []
    @State private var referenceNow = Date()
    @State private var selectedMonth: Date?
    @State private var selectedDay: Date?
    @State private var showsFullMonth = false
    @State private var selectedFilter: LedgerFilter = .all
    @State private var searchText = ""
    @State private var isSearchPresented = false
    @State private var showingGuide = false
    @State private var pendingDeletion: NoticeSnapshot?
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
                                searchText = ""
                            }
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .symbolVariant(.none)
                        }
                        .accessibilityLabel("Tìm kiếm")
                    }

                    Menu {
                        if !snapshots.isEmpty {
                            Picker("Bộ lọc", selection: $selectedFilter) {
                                Text("Tất cả").tag(LedgerFilter.all)
                                Text("Tiền ra").tag(LedgerFilter.outgoing)
                                Text("Tiền vào").tag(LedgerFilter.incoming)
                                Text("Cần xem lại").tag(LedgerFilter.needsAttention)
                            }
                            Divider()
                        }

                        Button {
                            showingGuide = true
                        } label: {
                            Label("Cách kết nối ngân hàng", systemImage: "link")
                        }
                    } label: {
                        Image(systemName: selectedFilter == .all
                              ? "line.3.horizontal.decrease"
                              : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityLabel("Bộ lọc và tùy chọn")
                    .accessibilityValue(selectedFilter == .all ? "" : filterMenuTitle(selectedFilter))
                }
            }
            .navigationDestination(for: NoticeSnapshot.self) { initial in
                TransactionDetailView(
                    initialSnapshot: initial,
                    latestSnapshot: snapshots.first { $0.id == initial.id },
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
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onAppear {
            reload()
            #if DEBUG
            applyDemoScreenIfNeeded()
            #endif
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

    @ViewBuilder
    private func rootContent(
        calendar: Calendar,
        availableMonths: [Date],
        effectiveMonth: Date,
        currentMonth: Date
    ) -> some View {
        if snapshots.isEmpty {
            if errorMessage == nil {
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
                text: $searchText,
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
        let normalized = LedgerFormat.normalizeForSearch(searchText)
        let isSearching = !normalized.isEmpty
        let isFiltered = selectedFilter != .all
        let showsCalendar = !isSearching && !isFiltered

        let monthSnapshots = snapshots.filter {
            Ledger.month(of: $0.receivedAt, calendar: calendar) == effectiveMonth
        }
        let monthItems = monthSnapshots.map(\.ledgerItem)
        let summary = Ledger.summary(monthItems, month: effectiveMonth, calendar: calendar)
        let grid = MonthGrid.make(monthItems, month: effectiveMonth, now: referenceNow, calendar: calendar)
        let effectiveDay = resolvedDay(selected: selectedDay, in: grid)
        let selectedCell = grid.cell(for: effectiveDay)

        let monthIndex = availableMonths.firstIndex(of: effectiveMonth)
        let canSwipePrevious = monthIndex.map { $0 + 1 < availableMonths.count } ?? false
        let canSwipeNext = monthIndex.map { $0 > 0 } ?? false

        let visibleSnapshots: [NoticeSnapshot]
        if isSearching {
            let queryDigits = LedgerFormat.hidesAmounts ? nil : LedgerFormat.searchDigits(from: normalized)
            visibleSnapshots = snapshots.filter {
                $0.matches(normalizedQuery: normalized, queryDigits: queryDigits)
            }
        } else if isFiltered {
            visibleSnapshots = monthSnapshots.filter { selectedFilter.includes($0) }
        } else if showsFullMonth {
            visibleSnapshots = monthSnapshots
        } else {
            visibleSnapshots = monthSnapshots.filter {
                calendar.startOfDay(for: $0.receivedAt) == effectiveDay
            }
        }

        let groupedDays = Ledger.days(visibleSnapshots.map(\.ledgerItem), calendar: calendar)
        let snapshotsByID = Dictionary(uniqueKeysWithValues: visibleSnapshots.map { ($0.id, $0) })

        return List {
            if showsCalendar {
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
                        selectedFilter = .needsAttention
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
                    if visibleSnapshots.isEmpty {
                        Text("Chưa có giao dịch trong ngày này.")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .padding(.vertical, 12)
                            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 12, trailing: 20))
                            .listRowSeparator(.hidden)
                            .listRowBackground(LedgerColors.canvas)
                    } else {
                        ForEach(visibleSnapshots) { snapshot in
                            transactionLinkRow(snapshot: snapshot, calendar: calendar)
                        }
                    }
                } else {
                    groupedTransactionSections(
                        groupedDays: groupedDays,
                        snapshotsByID: snapshotsByID,
                        grid: grid,
                        calendar: calendar
                    )
                }
            } else {
                if isFiltered && !isSearching {
                    HStack(spacing: 8) {
                        Text(verbatim: filterMenuTitle(selectedFilter))
                            .font(AppFont.sectionHeading)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Button("Bỏ lọc") {
                            selectedFilter = .all
                        }
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)
                }

                if groupedDays.isEmpty && !isSearching {
                    ContentUnavailableView(
                        "Không có giao dịch phù hợp",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("Thử chọn tháng khác hoặc bỏ bộ lọc.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)
                } else {
                    groupedTransactionSections(
                        groupedDays: groupedDays,
                        snapshotsByID: snapshotsByID,
                        grid: isSearching ? nil : grid,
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
            if isSearching && groupedDays.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
    }

    @ViewBuilder
    private func dayHeroSection(
        day: Date,
        cell: CalendarDayCell?,
        summary: MonthSummary,
        calendar: Calendar
    ) -> some View {
        let dayNumber = calendar.component(.day, from: day)
        let weekday = LedgerFormat.weekdayName(day, calendar: calendar)
        let dayOutgoing = cell?.outgoing ?? 0
        let dayIncoming = cell?.incoming ?? 0
        let dayItemCount = cell?.itemCount ?? 0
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
                Text(dayItemCount == 0 ? "Không có giao dịch" : "Không tính vào thu chi")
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
            dayItemCount: dayItemCount,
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
        groupedDays: [LedgerDay<PersistentIdentifier>],
        snapshotsByID: [PersistentIdentifier: NoticeSnapshot],
        grid: MonthGrid?,
        calendar: Calendar
    ) -> some View {
        ForEach(groupedDays, id: \.day) { dayGroup in
            Section {
                ForEach(dayGroup.ids, id: \.self) { id in
                    if let snapshot = snapshotsByID[id] {
                        transactionLinkRow(snapshot: snapshot, calendar: calendar)
                    }
                }
            } header: {
                let headerTitle = LedgerFormat.dayHeader(dayGroup.day, now: referenceNow, calendar: calendar)
                let dayTotal = dayNetHeaderText(day: dayGroup.day, ids: dayGroup.ids, snapshotsByID: snapshotsByID, grid: grid)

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

    private func dayNetHeaderText(
        day: Date,
        ids: [PersistentIdentifier],
        snapshotsByID: [PersistentIdentifier: NoticeSnapshot],
        grid: MonthGrid?
    ) -> String? {
        if let cell = grid?.cell(for: day), selectedFilter == .all {
            guard cell.incoming > 0 || cell.outgoing > 0 else { return nil }
            let net = Int64(clamping: Int128(cell.incoming) - Int128(cell.outgoing))
            return LedgerFormat.netPlainAmount(net, showPlus: true)
        }
        var incoming: Int64 = 0
        var outgoing: Int64 = 0
        var hasCounted = false
        for id in ids {
            guard let snap = snapshotsByID[id], snap.isCounted, let amount = snap.amount else { continue }
            hasCounted = true
            if snap.direction == .incoming {
                incoming = Int64(clamping: Int128(incoming) + Int128(amount))
            } else if snap.direction == .outgoing {
                outgoing = Int64(clamping: Int128(outgoing) + Int128(amount))
            }
        }
        guard hasCounted else { return nil }
        let net = Int64(clamping: Int128(incoming) - Int128(outgoing))
        return LedgerFormat.netPlainAmount(net, showPlus: true)
    }

    private func dayHeroVoiceOverLabel(
        day: Date,
        weekday: String,
        dayOutgoing: Int64,
        dayIncoming: Int64,
        dayItemCount: Int,
        summary: MonthSummary,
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
            parts.append(dayItemCount == 0 ? "không có giao dịch" : "không tính vào thu chi")
        }
        parts.append("cả tháng tiền ra \(LedgerFormat.displayAmount(summary.outgoing)), tiền vào \(LedgerFormat.displayAmount(summary.incoming))")
        return LedgerFormat.spoken(parts.joined(separator: ", "))
    }

    private func filterMenuTitle(_ filter: LedgerFilter) -> String {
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
            pruneNavigationPath()
            resetSelectionIfEmpty()
        } catch {
            errorMessage = "Không đọc được danh sách thông báo."
        }
    }

    @MainActor
    private func deleteNotice(id: PersistentIdentifier) throws {
        try NoticeSnapshotQueries.delete(id: id, in: context)
        snapshots.removeAll { $0.id == id }
        pruneNavigationPath()
        resetSelectionIfEmpty()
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
        selectedFilter = .all
        searchText = ""
        isSearchPresented = false
    }

    @MainActor
    private func reprocessNotice(id: PersistentIdentifier) throws {
        try NoticeSnapshotQueries.reprocess(id: id, in: context)
        reload()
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
                let snapshot = SavedEntrySnapshot(
                    amount: target.amount ?? 85_000,
                    direction: target.direction ?? .outgoing,
                    categoryID: target.categoryID,
                    content: target.memo ?? "",
                    date: target.receivedAt,
                    cardID: target.cardID
                )
                QuickEntryRouter.shared.showDemoSavedToast(
                    noticeID: target.id,
                    snapshot: snapshot,
                    categoryName: target.categoryName
                )
            }
        case .quickReview:
            if let target = snapshots.first(where: { $0.needsReview }) {
                QuickEntryRouter.shared.openReview(target)
            }
        default:
            break
        }
    }
    #endif
}
