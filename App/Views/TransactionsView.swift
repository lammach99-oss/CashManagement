import CashCore
import Combine
import SwiftData
import SwiftUI
import UIKit

struct TransactionsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var snapshots: [NoticeSnapshot] = []
    @State private var navigationPath: [NoticeSnapshot] = []
    @State private var referenceNow = Date()
    @State private var selectedMonth: Date?
    @State private var selectedFilter: LedgerFilter = .all
    @State private var searchText = ""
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

        NavigationStack(path: $navigationPath) {
            rootContent(
                calendar: calendar,
                availableMonths: availableMonths,
                effectiveMonth: effectiveMonth
            )
            .overlay(alignment: .bottomTrailing) {
                if !snapshots.isEmpty && !dynamicTypeSize.isAccessibilitySize {
                    quickEntryFloatingButton
                        .padding(.trailing, 16)
                        .padding(.bottom, 16)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !snapshots.isEmpty && dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 0) {
                        Divider()
                        quickEntryInsetButton
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    }
                    .background(LedgerColors.canvas)
                }
            }
            .navigationTitle("Giao dịch")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Kết nối") {
                        showingGuide = true
                    }
                    .font(AppFont.labelStrong)
                    .accessibilityLabel("Cách kết nối ngân hàng")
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
        effectiveMonth: Date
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
                effectiveMonth: effectiveMonth
            )
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: LedgerFormat.hidesAmounts ? "Tìm nội dung" : "Tìm nội dung hoặc số tiền")
        }
    }

    private func transactionsList(
        calendar: Calendar,
        availableMonths: [Date],
        effectiveMonth: Date
    ) -> some View {
        let normalized = LedgerFormat.normalizeForSearch(searchText)
        let isSearching = !normalized.isEmpty

        let summary: MonthSummary?
        let visibleSnapshots: [NoticeSnapshot]

        if isSearching {
            summary = nil
            let queryDigits = LedgerFormat.hidesAmounts ? nil : LedgerFormat.searchDigits(from: normalized)
            visibleSnapshots = snapshots.filter {
                $0.matches(normalizedQuery: normalized, queryDigits: queryDigits)
            }
        } else {
            let monthSnapshots = snapshots.filter {
                Ledger.month(of: $0.receivedAt, calendar: calendar) == effectiveMonth
            }
            summary = Ledger.summary(
                monthSnapshots.map(\.ledgerItem),
                month: effectiveMonth,
                calendar: calendar
            )
            visibleSnapshots = monthSnapshots.filter { selectedFilter.includes($0) }
        }

        let groupedDays = Ledger.days(visibleSnapshots.map(\.ledgerItem), calendar: calendar)
        let snapshotsByID = Dictionary(uniqueKeysWithValues: visibleSnapshots.map { ($0.id, $0) })
        let monthSelection = Binding<Date>(
            get: { effectiveMonth },
            set: { month in
                let currentMonth = Ledger.month(of: referenceNow, calendar: calendar)
                selectedMonth = month == currentMonth ? nil : month
            }
        )

        return List {
            if let summary, !isSearching {
                MonthSummarySection(
                    selectedMonth: monthSelection,
                    availableMonths: availableMonths,
                    summary: summary,
                    calendar: calendar
                )

                Section {
                    Picker("Bộ lọc giao dịch", selection: $selectedFilter) {
                        ForEach(LedgerFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            if groupedDays.isEmpty && !isSearching {
                Section {
                    ContentUnavailableView(
                        "Không có giao dịch phù hợp",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("Thử chọn tháng khác hoặc bỏ bộ lọc.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(groupedDays, id: \.day) { dayGroup in
                    Section {
                        ForEach(dayGroup.ids, id: \.self) { id in
                            if let snapshot = snapshotsByID[id] {
                                NavigationLink(value: snapshot) {
                                    TransactionRow(snapshot: snapshot, calendar: calendar)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("Xóa") {
                                        pendingDeletion = snapshot
                                    }
                                    .tint(LedgerColors.destructive)
                                }
                            }
                        }
                        .listRowBackground(LedgerColors.surface)
                    } header: {
                        Text(LedgerFormat.dayHeader(dayGroup.day, now: referenceNow, calendar: calendar))
                            .font(AppFont.labelStrong)
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(8)
        .contentMargins(.bottom, dynamicTypeSize.isAccessibilitySize ? 0 : 96, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .overlay {
            if isSearching && groupedDays.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
    }

    private var quickEntryFloatingButton: some View {
        Button {
            QuickEntryRouter.shared.openNew()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(AppFont.strong)
                    .accessibilityHidden(true)
                Text("Nhập")
                    .font(AppFont.strong)
            }
            .foregroundStyle(LedgerColors.onAccent)
            .padding(.horizontal, 18)
            .frame(minHeight: 48)
            .background(LedgerColors.action, in: Capsule())
            .shadow(color: LedgerColors.pocketShadow, radius: 8, x: 0, y: 4)
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.94, pressedOpacity: 0.9))
        .accessibilityLabel("Nhập giao dịch")
    }

    private var quickEntryInsetButton: some View {
        Button {
            QuickEntryRouter.shared.openNew()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(AppFont.strong)
                    .accessibilityHidden(true)
                Text("Nhập")
                    .font(AppFont.strong)
            }
            .foregroundStyle(LedgerColors.onAccent)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(LedgerColors.action, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.9))
        .accessibilityLabel("Nhập giao dịch")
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
        selectedFilter = .all
        searchText = ""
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

private struct MonthSummarySection: View {
    @Binding var selectedMonth: Date
    let availableMonths: [Date]
    let summary: MonthSummary
    let calendar: Calendar

    var body: some View {
        Section {
            PocketContainer(showsShadow: false, horizontalPadding: 20, verticalPadding: 22) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 8) {
                        Menu {
                            Picker("Chọn tháng", selection: $selectedMonth) {
                                ForEach(availableMonths, id: \.self) { month in
                                    Text(LedgerFormat.monthTitle(month, calendar: calendar))
                                        .tag(month)
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Text(LedgerFormat.monthTitle(selectedMonth, calendar: calendar))
                                    .font(AppFont.strong)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(AppFont.labelStrong)
                            }
                            .foregroundStyle(LedgerColors.onPocket)
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .tint(LedgerColors.onPocket)
                        .accessibilityLabel("Chọn tháng")
                        .accessibilityValue(LedgerFormat.monthTitle(selectedMonth, calendar: calendar))

                        Spacer(minLength: 8)

                        PrivacyEyeButton()
                            .padding(.trailing, -10)
                    }
                    .padding(.vertical, -8)

                    MonthSummaryRow(
                        label: "Tiền ra",
                        amount: summary.outgoing > 0
                            ? LedgerFormat.signedAmount(summary.outgoing, direction: .outgoing)
                            : LedgerFormat.displayAmount(0),
                        amountFont: AppFont.subtotal,
                        amountColor: summary.outgoing > 0 ? LedgerColors.pocketMoneyOut : LedgerColors.pocketSecondary
                    )

                    MonthSummaryRow(
                        label: "Tiền vào",
                        amount: summary.incoming > 0
                            ? LedgerFormat.signedAmount(summary.incoming, direction: .incoming)
                            : LedgerFormat.displayAmount(0),
                        amountFont: AppFont.strong,
                        amountColor: summary.incoming > 0 ? LedgerColors.pocketMoneyIn : LedgerColors.pocketSecondary
                    )
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } footer: {
            if let footer = LedgerFormat.exclusionFooter(
                reviewCount: summary.reviewCount,
                duplicateCount: summary.duplicateCount
            ) {
                Text(footer)
                    .font(AppFont.label)
            }
        }
    }
}

private struct MonthSummaryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let label: String
    let amount: String
    let amountFont: Font
    let amountColor: Color

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        labelView.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 8)
                        amountView
                    }
                    stacked
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 2) {
            labelView
            amountView
        }
    }

    private var labelView: some View {
        Text(label)
            .font(AppFont.label)
            .foregroundStyle(LedgerColors.pocketSecondary)
    }

    private var amountView: some View {
        AmountText(value: amount)
            .font(amountFont)
            .foregroundStyle(amountColor)
            .layoutPriority(1)
    }
}
