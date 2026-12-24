import CashCore
import Combine
import SwiftData
import SwiftUI
import UIKit

struct TransactionsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase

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
            .navigationTitle("Giao dịch")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingGuide = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                    }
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
                "Xóa thông báo này?",
                isPresented: hasDeletion,
                titleVisibility: .visible,
                presenting: pendingDeletion
            ) { target in
                Button("Xóa thông báo", role: .destructive) {
                    do {
                        try deleteNotice(id: target.id)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                Button("Hủy", role: .cancel) {}
            } message: { _ in
                Text("Thông báo gốc và kết quả phân tích sẽ bị xóa khỏi iPhone.")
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
                        showingGuide = true
                    } label: {
                        Text("Xem cách kết nối")
                            .foregroundStyle(LedgerColors.onAccent)
                    }
                    .buttonStyle(.borderedProminent)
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
                        prompt: "Tìm nội dung hoặc số tiền")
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
            let queryDigits = LedgerFormat.searchDigits(from: normalized)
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
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(8)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .overlay {
            if isSearching && groupedDays.isEmpty {
                ContentUnavailableView.search(text: searchText)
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
            let fetched = try context.fetch(FetchDescriptor<StoredNotice>(
                sortBy: [SortDescriptor(\.receivedAt, order: .reverse)]
            ))
            snapshots = fetched.map(NoticeSnapshot.init)
            resetSelectionIfEmpty()
        } catch {
            errorMessage = "Không đọc được danh sách thông báo."
        }
    }

    @MainActor
    private func fetchRecord(id: PersistentIdentifier) throws -> StoredNotice? {
        let all = try context.fetch(FetchDescriptor<StoredNotice>())
        return all.first { $0.persistentModelID == id }
    }

    @MainActor
    private func deleteNotice(id: PersistentIdentifier) throws {
        if let record = try fetchRecord(id: id) {
            try NoticeStore.delete(record, in: context)
        }
        snapshots.removeAll { $0.id == id }
        resetSelectionIfEmpty()
    }

    private func resetSelectionIfEmpty() {
        guard snapshots.isEmpty else { return }
        selectedMonth = nil
        selectedFilter = .all
        searchText = ""
    }

    @MainActor
    private func reprocessNotice(id: PersistentIdentifier) throws {
        guard let record = try fetchRecord(id: id) else {
            throw NoticeError.resultSave
        }
        try NoticeStore.process(record, in: context)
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
                                .font(.headline)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.footnote.weight(.semibold))
                            Spacer()
                        }
                        .foregroundStyle(LedgerColors.onPocket)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .tint(LedgerColors.onPocket)
                    .padding(.vertical, -8)
                    .accessibilityLabel("Chọn tháng")
                    .accessibilityValue(LedgerFormat.monthTitle(selectedMonth, calendar: calendar))

                    MonthSummaryRow(
                        label: "Tiền ra",
                        amount: summary.outgoing > 0
                            ? LedgerFormat.signedAmount(summary.outgoing, direction: .outgoing)
                            : LedgerFormat.unsignedAmount(0),
                        amountFont: WalletTypography.amount(.title),
                        amountColor: LedgerColors.onPocket
                    )

                    MonthSummaryRow(
                        label: "Tiền vào",
                        amount: summary.incoming > 0
                            ? LedgerFormat.signedAmount(summary.incoming, direction: .incoming)
                            : LedgerFormat.unsignedAmount(0),
                        amountFont: .headline,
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
            .font(.subheadline)
            .foregroundStyle(LedgerColors.pocketSecondary)
    }

    private var amountView: some View {
        AmountText(value: amount)
            .font(amountFont)
            .foregroundStyle(amountColor)
            .layoutPriority(1)
    }
}

private struct TransactionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var minimumMemoWidth: CGFloat = 80

    let snapshot: NoticeSnapshot
    let calendar: Calendar

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        leadingBadge
                        // Measure the space needed for a column, independent of memo length.
                        textColumn
                            .frame(minWidth: minimumMemoWidth, idealWidth: minimumMemoWidth, alignment: .leading)
                        Spacer(minLength: 8)
                        if let amountText {
                            amountView(amountText)
                        }
                    }
                    stacked
                }
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { [badgeSize] in $0[.leading] + badgeSize + 12 }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voiceOverLabel)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                leadingBadge
                textColumn
            }
            if let amountText {
                amountView(amountText)
            }
        }
    }

    private var leadingBadge: some View {
        Image(systemName: badgeSymbol)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(badgeForeground)
            .frame(width: badgeSize, height: badgeSize)
            .background(badgeFill, in: Circle())
            .accessibilityHidden(true)
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: snapshot.rowTitle)
                .font(.body)
                .foregroundStyle(.primary)
                .lineLimit(2)

            Text(verbatim: "\(snapshot.sourceName) · \(LedgerFormat.time(snapshot.receivedAt, calendar: calendar))")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

            if snapshot.needsReview {
                status("Cần xem lại", symbol: "exclamationmark.circle")
            }

            if snapshot.possibleDuplicate {
                status("Có thể trùng", symbol: "doc.on.doc")
            }
        }
    }

    private func status(_ title: String, symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(title)
        }
        .font(.footnote)
        .foregroundStyle(LedgerColors.attention)
    }

    private func amountView(_ text: String) -> some View {
        let color: Color = snapshot.direction == .incoming ? LedgerColors.moneyIn : .primary
        return AmountText(value: text)
            .font(.body.weight(.semibold))
            .foregroundStyle(snapshot.possibleDuplicate ? .secondary : color)
            .layoutPriority(1)
    }

    private var amountText: String? {
        guard let amount = snapshot.amount, let direction = snapshot.direction else {
            return nil
        }
        return LedgerFormat.signedAmount(amount, direction: direction)
    }

    private var badgeSymbol: String {
        if snapshot.needsReview {
            return "exclamationmark"
        }
        switch snapshot.direction {
        case .incoming: return "arrow.down.left"
        case .outgoing: return "arrow.up.right"
        case nil: return "exclamationmark"
        }
    }

    private var badgeForeground: Color {
        if snapshot.needsReview {
            return LedgerColors.attention
        }
        switch snapshot.direction {
        case .incoming: return LedgerColors.moneyIn
        case .outgoing: return .primary
        case nil: return LedgerColors.attention
        }
    }

    private var badgeFill: Color {
        if snapshot.needsReview {
            return LedgerColors.attention.opacity(0.14)
        }
        switch snapshot.direction {
        case .incoming: return LedgerColors.moneyIn.opacity(0.14)
        case .outgoing: return LedgerColors.neutralBadgeFill
        case nil: return LedgerColors.attention.opacity(0.14)
        }
    }

    private var voiceOverLabel: String {
        var parts: [String] = []
        if let amountText, let direction = snapshot.direction {
            parts.append(direction == .incoming ? "Tiền vào" : "Tiền ra")
            parts.append(amountText)
            if let memo = snapshot.singleLineMemo {
                parts.append(memo)
            }
        } else {
            parts.append(snapshot.rowTitle)
        }
        parts.append("\(snapshot.sourceName) lúc \(LedgerFormat.time(snapshot.receivedAt, calendar: calendar))")
        if snapshot.needsReview {
            parts.append("cần xem lại")
        }
        if snapshot.possibleDuplicate {
            parts.append("có thể trùng")
        }
        return parts.joined(separator: ", ") + "."
    }
}
