import CashCore
import Photos
import PhotosUI
import SwiftData
import SwiftUI
import UIKit

enum CreditSegment: Hashable, CaseIterable {
    case debts
    case lent

    var title: String {
        switch self {
        case .debts: return "Tôi nợ"
        case .lent: return "Cho vay"
        }
    }

    func includes(_ kind: CreditKind) -> Bool {
        switch self {
        case .debts: return kind == .card || kind == .loan
        case .lent: return kind == .lent
        }
    }
}

enum CreditRoute: Hashable {
    case detail(PersistentIdentifier)
    case transaction(NoticeSnapshot)
}

struct CreditFormPresentation: Identifiable {
    let id = UUID()
    let editingID: PersistentIdentifier?
    let initialKind: CreditKind?
}

struct CreditPayPresentation: Identifiable {
    let id = UUID()
    let credit: CreditSnapshot
    let transfer: Transfer?
}

struct InstallmentPresentation: Identifiable {
    let id = UUID()
    let editingID: PersistentIdentifier?
    let demoPrefill: Bool
}

struct CreditsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    let isSelected: Bool

    @State private var credits: [CreditSnapshot] = []
    @State private var totals: CreditTotals?
    @State private var segment: CreditSegment = Self.initialSegment()
    @State private var navigationPath: [CreditRoute] = []
    @State private var showDone = false
    @State private var photo: PhotosPickerItem?
    @State private var pickingPhoto = false
    @State private var formPresentation: CreditFormPresentation?
    @State private var payPresentation: CreditPayPresentation?
    @State private var installmentPresentation: InstallmentPresentation?
    @State private var errorMessage: String?
    #if DEBUG
    @State private var didApplyDemoScreen = false
    #endif

    private var reminders: Reminders { Reminders.shared }
    private var privacy: Privacy { Privacy.shared }

    private var pendingCreditID: PersistentIdentifier? {
        let lock = AppLock.shared
        guard isSelected, !lock.isLocked, !lock.isCovered, totals != nil,
              formPresentation == nil, payPresentation == nil, installmentPresentation == nil,
              reminders.openedRecurring.isEmpty else { return nil }
        return reminders.openedCredit
    }

    private var segmentItems: [CreditSnapshot] {
        credits.filter { segment.includes($0.kind) }
    }

    private var openItems: [CreditSnapshot] {
        segmentItems.filter { !$0.isDone }
    }

    private var scheduledItems: [CreditSnapshot] {
        openItems.filter { $0.schedule != .none }
    }

    private var unscheduledItems: [CreditSnapshot] {
        openItems.filter { $0.schedule == .none }
    }

    private var doneItems: [CreditSnapshot] {
        segmentItems.filter { $0.isDone }
    }

    private var scheduledDueTotal: Int64 {
        scheduledItems.reduce(Int64(0)) { partial, item in
            let amount = CreditFormat.amountToPayNow(for: item) ?? 0
            return Int64(clamping: Int128(partial) + Int128(max(0, amount)))
        }
    }

    private var unscheduledTotal: Int64 {
        unscheduledItems.reduce(Int64(0)) { partial, item in
            Int64(clamping: Int128(partial) + Int128(max(0, item.status.owed)))
        }
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private var segmentBinding: Binding<CreditSegment> {
        Binding(
            get: { segment },
            set: { newSegment in
                guard newSegment != segment else { return }
                if reduceMotion {
                    segment = newSegment
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        segment = newSegment
                    }
                }
            }
        )
    }

    var body: some View {
        let calendar = LedgerFormat.calendar

        NavigationStack(path: $navigationPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    CreditsSummaryHeader(totals: totals)

                    if reminders.isDenied {
                        remindersDeniedRow
                    }

                    Picker("Phân loại", selection: segmentBinding) {
                        ForEach(CreditSegment.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if openItems.isEmpty && doneItems.isEmpty {
                        emptySegmentSection
                    } else {
                        if !scheduledItems.isEmpty {
                            creditRowsSection(
                                title: segment == .debts ? "Cần trả sắp tới" : "Cần thu",
                                total: scheduledDueTotal,
                                items: scheduledItems,
                                calendar: calendar
                            )
                        }

                        if !unscheduledItems.isEmpty {
                            creditRowsSection(
                                title: "Không hẹn ngày",
                                total: unscheduledTotal,
                                items: unscheduledItems,
                                calendar: calendar
                            )
                        }

                        if openItems.isEmpty {
                            Text(segment == .debts
                                 ? "Không còn khoản nợ nào đang mở."
                                 : "Không còn khoản cho vay nào đang mở.")
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                        }

                        if !doneItems.isEmpty {
                            doneSection
                        }
                    }

                    toolsSection
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .readableColumn()
            .clearsBottomBar()
            .refreshableWithSync()
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Tín dụng")
            .largeTitleOnPhone()
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        #if DEBUG
                        if DemoScreen.current != nil { return }
                        #endif
                        privacy.hidesAmounts.toggle()
                    } label: {
                        Image(systemName: LedgerFormat.hidesAmounts ? "eye.slash" : "eye")
                            .symbolVariant(.none)
                    }
                    .accessibilityLabel(LedgerFormat.hidesAmounts ? "Hiện số tiền" : "Che số tiền")

                    Menu {
                        Button {
                            pickingPhoto = true
                        } label: {
                            Label("Đọc từ ảnh", systemImage: "text.viewfinder")
                        }
                        .disabled(photo != nil)

                        Button {
                            formPresentation = CreditFormPresentation(editingID: nil, initialKind: .card)
                        } label: {
                            Label("Thẻ tín dụng, ví trả sau", systemImage: "creditcard")
                        }

                        Button {
                            formPresentation = CreditFormPresentation(editingID: nil, initialKind: .loan)
                        } label: {
                            Label("Khoản vay", systemImage: "banknote")
                        }

                        Button {
                            installmentPresentation = InstallmentPresentation(editingID: nil, demoPrefill: false)
                        } label: {
                            Label("Trả góp", systemImage: "percent")
                        }

                        Button {
                            formPresentation = CreditFormPresentation(editingID: nil, initialKind: .lent)
                        } label: {
                            Label("Cho người khác vay", systemImage: "person.2")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .symbolVariant(.none)
                    }
                    .accessibilityLabel("Thêm khoản")
                }
            }
            .navigationDestination(for: CreditRoute.self) { route in
                switch route {
                case .detail(let creditID):
                    CreditDetailView(
                        creditID: creditID,
                        initialSnapshot: credits.first { $0.id == creditID }
                    )
                case .transaction(let initial):
                    TransactionDetailView(
                        initialSnapshot: initial,
                        calendar: calendar,
                        onReprocess: { id in
                            try NoticeSnapshotQueries.reprocess(id: id, in: context)
                        },
                        onDelete: { id in
                            try NoticeSnapshotQueries.delete(id: id, in: context)
                        }
                    )
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if photo != nil { ProgressView("Đang đọc ảnh…") }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images, photoLibrary: .shared())
        .task(id: photo) {
            guard let selected = photo else { return }
            defer { if selected == photo { photo = nil } }
            do {
                let capture = try await ScreenCapture.recognize(selected)
                try QuickEntryRouter.shared.queue(capture)
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .sheet(item: $formPresentation) { presentation in
            CreditFormSheet(
                editingID: presentation.editingID,
                initialKind: presentation.initialKind,
                onOpenInstallment: {
                    formPresentation = nil
                    Task { @MainActor in
                        installmentPresentation = InstallmentPresentation(editingID: nil, demoPrefill: false)
                    }
                },
                onSaved: showSavedKind
            )
        }
        .sheet(item: $payPresentation) { presentation in
            CreditPaySheet(
                credit: presentation.credit,
                explicitTransfer: presentation.transfer
            )
        }
        .sheet(item: $installmentPresentation) { presentation in
            InstallmentCalculatorSheet(
                editingID: presentation.editingID,
                demoPrefill: presentation.demoPrefill,
                onSaved: showSavedKind
            )
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onLedgerRefresh {
            reload(animate: totals != nil)
            #if DEBUG
            applyDemoScreenIfNeeded()
            #endif
        }
        .task(id: pendingCreditID) {
            await handleOpenedCreditIfNeeded()
        }
    }

    // MARK: - Sections

    private func creditRowsSection(
        title: String,
        total: Int64,
        items: [CreditSnapshot],
        calendar: Calendar
    ) -> some View {
        let totalText = LedgerFormat.displayPlainAmount(total)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: title)
                    .font(AppFont.sectionHeading)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 8)

                if total > 0 {
                    Text(verbatim: totalText)
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityLabel(LedgerFormat.spoken(totalText))
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, credit in
                    CreditListRow(
                        credit: credit,
                        calendar: calendar,
                        onOpen: {
                            navigationPath.append(.detail(credit.id))
                        },
                        onPay: {
                            payPresentation = CreditPayPresentation(credit: credit, transfer: nil)
                        }
                    )

                    if index < items.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                    }
                }
            }
        }
    }

    private var remindersDeniedRow: some View {
        VStack(spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        deniedLabel
                        openSettingsButton
                    }
                } else {
                    HStack(spacing: 10) {
                        deniedLabel
                        Spacer(minLength: 8)
                        openSettingsButton
                    }
                }
            }
            .padding(.vertical, 4)

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)
        }
    }

    private var deniedLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: "bell.slash")
                .symbolVariant(.none)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .accessibilityHidden(true)
            Text("Thông báo đang tắt")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var openSettingsButton: some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        } label: {
            Text("Mở Cài đặt")
                .font(AppFont.labelStrong)
                .foregroundStyle(.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptySegmentSection: some View {
        VStack(spacing: 14) {
            Image(systemName: segment == .debts ? "creditcard" : "person.2")
                .symbolVariant(.none)
                .font(AppFont.hero)
                .foregroundStyle(LedgerColors.secondaryText)
                .accessibilityHidden(true)

            Text(segment == .debts
                 ? "Chưa có thẻ tín dụng, khoản vay hay trả góp nào."
                 : "Chưa có khoản cho người khác vay nào.")
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                formPresentation = CreditFormPresentation(
                    editingID: nil,
                    initialKind: segment == .lent ? .lent : nil
                )
            } label: {
                Text("Thêm khoản")
                    .font(AppFont.strong)
                    .foregroundStyle(LedgerColors.onAccent)
                    .padding(.horizontal, 24)
                    .frame(minHeight: 48)
                    .background(
                        LedgerColors.action,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var doneSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    showDone.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showDone.toggle()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: "Đã xong (\(doneItems.count))")
                        .font(AppFont.sectionHeading)
                        .foregroundStyle(LedgerColors.accent)
                    Spacer(minLength: 8)
                    Image(systemName: showDone ? "chevron.up" : "chevron.down")
                        .symbolVariant(.none)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đã xong, \(doneItems.count) khoản")
            .accessibilityValue(showDone ? "Đang mở" : "Đang thu gọn")
            .accessibilityHint(showDone ? "Chạm để thu gọn" : "Chạm để mở rộng")

            if showDone {
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                ForEach(Array(doneItems.enumerated()), id: \.element.id) { index, credit in
                    Button {
                        navigationPath.append(.detail(credit.id))
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: credit.name)
                                    .font(AppFont.rowTitle)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(credit.kind == .lent ? "Đã thu hết" : "Đã trả hết")
                                    .font(AppFont.label)
                                    .foregroundStyle(LedgerColors.secondaryText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "chevron.right")
                                .symbolVariant(.none)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 10)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(credit.name), \(credit.kind == .lent ? "đã thu hết" : "đã trả hết").")

                    if index < doneItems.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                    }
                }
            }
        }
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Công cụ")
                .font(AppFont.sectionHeading)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            Button {
                installmentPresentation = InstallmentPresentation(editingID: nil, demoPrefill: false)
            } label: {
                HStack(spacing: 12) {
                    Text("Tính trả góp")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .symbolVariant(.none)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Loading

    private func showSavedKind(_ kind: CreditKind) {
        segmentBinding.wrappedValue = kind == .lent ? .lent : .debts
        reload(animate: false)
    }

    @MainActor
    private func reload(animate: Bool) {
        do {
            let loadedCredits = try CreditStore.load(in: context)
            let loadedTotals = try CreditStore.totals(in: context)
            let shouldAnimate = animate && !reduceMotion && (loadedCredits != credits || loadedTotals != totals)
            if shouldAnimate {
                withAnimation(.easeOut(duration: 0.25)) {
                    credits = loadedCredits
                    totals = loadedTotals
                }
            } else {
                credits = loadedCredits
                totals = loadedTotals
            }
            pruneNavigationPath()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pruneNavigationPath() {
        let validIDs = Set(credits.map(\.id))
        navigationPath.removeAll { route in
            if case .detail(let id) = route {
                return !validIDs.contains(id)
            }
            return false
        }
    }

    @MainActor
    private func handleOpenedCreditIfNeeded() async {
        guard let targetID = pendingCreditID else { return }
        // A detail editor may have opened while the route waited for the tab or lock.
        do { try await reminders.waitForSheets() } catch { return }
        guard pendingCreditID == targetID else { return }
        if let match = credits.first(where: { $0.id == targetID }) {
            segment = match.kind == .lent ? .lent : .debts
            navigationPath = [.detail(match.id)]
        }
        reminders.openedCredit = nil
    }

    private static func initialSegment() -> CreditSegment {
        #if DEBUG
        if DemoScreen.current == .creditLent {
            return .lent
        }
        #endif
        return .debts
    }

    #if DEBUG
    @MainActor
    private func applyDemoScreenIfNeeded() {
        guard !didApplyDemoScreen, let screen = DemoScreen.current else { return }
        didApplyDemoScreen = true
        switch screen {
        case .creditDebts:
            segment = .debts
        case .creditLent:
            segment = .lent
        case .creditForm:
            segment = .debts
            formPresentation = CreditFormPresentation(editingID: nil, initialKind: .card)
        case .screenCard:
            if let card = credits.first(where: { $0.kind == .card }) {
                navigationPath = [.detail(card.id)]
            }
        case .creditDetail:
            segment = .debts
            if let planCredit = credits.first(where: { $0.plan != nil }) ?? credits.first(where: { $0.kind != .lent }) {
                navigationPath = [.detail(planCredit.id)]
            }
        case .creditPay:
            segment = .debts
            if let target = credits.first(where: { !$0.isDone && $0.kind == .card })
                ?? credits.first(where: { !$0.isDone }) {
                payPresentation = CreditPayPresentation(credit: target, transfer: nil)
            }
        case .installment:
            segment = .debts
            installmentPresentation = InstallmentPresentation(editingID: nil, demoPrefill: true)
        case .creditEmpty:
            segment = .debts
        default:
            break
        }
    }
    #endif
}

private struct CreditsSummaryHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let totals: CreditTotals?

    private var debtsAmount: Int64 { totals?.debts ?? 0 }
    private var lentAmount: Int64 { totals?.lent ?? 0 }
    private var netAmount: Int64 { totals?.net ?? 0 }

    var body: some View {
        let debtsText = LedgerFormat.displayAmount(debtsAmount)

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                AmountText(value: debtsText, smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(.primary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: debtsAmount)

                Text("Tổng nợ")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LedgerFormat.spoken("Tổng nợ, \(debtsText)."))

            secondaryFigures
        }
    }

    @ViewBuilder
    private var secondaryFigures: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                lentColumn
                netColumn
            }
        } else {
            HStack(alignment: .top, spacing: 24) {
                lentColumn
                netColumn
                Spacer(minLength: 0)
            }
        }
    }

    private var lentColumn: some View {
        let text = LedgerFormat.displayPlainAmount(lentAmount)
        return VStack(alignment: .leading, spacing: 3) {
            Text("Đang cho vay")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: text)
                .font(AppFont.heading)
                .foregroundStyle(lentAmount > 0 ? LedgerColors.moneyIn : LedgerColors.secondaryText)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: lentAmount)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken("Đang cho vay, \(LedgerFormat.displayAmount(lentAmount))."))
    }

    private var netColumn: some View {
        let text = LedgerFormat.netPlainAmount(netAmount)
        return VStack(alignment: .leading, spacing: 3) {
            Text("Tài sản sau nợ")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            AmountText(value: text)
                .font(AppFont.heading)
                .foregroundStyle(netAmount < 0 ? LedgerColors.moneyOut : .primary)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: netAmount)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken("Tài sản sau nợ, \(LedgerFormat.balanceAmount(netAmount))."))
    }
}

private struct CreditListRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let credit: CreditSnapshot
    let calendar: Calendar
    let onOpen: () -> Void
    let onPay: () -> Void

    private var stateDisplay: CreditFormat.StateDisplay {
        CreditFormat.stateDisplay(for: credit, calendar: calendar)
    }

    private var isOverLimit: Bool {
        guard credit.kind == .card, let limit = credit.limit, limit > 0 else { return false }
        return credit.status.owed > limit
    }

    private var overLimitFragment: String? {
        guard isOverLimit, let limit = credit.limit else { return nil }
        return "vượt hạn mức \(LedgerFormat.displayPlainAmount(credit.status.owed - limit))"
    }

    private var subtitleText: String {
        if stateDisplay.isOverdue {
            if let overLimitFragment {
                return "\(stateDisplay.text), \(overLimitFragment)"
            }
            return stateDisplay.text
        }
        if let plan = credit.plan, plan.months > 0 {
            if LedgerFormat.hidesAmounts {
                if let due = credit.status.due, case .toPay = credit.status.state {
                    let prefix = credit.kind == .lent ? "Hẹn" : "Hạn"
                    return "\(prefix) \(LedgerFormat.dayMonth(due, calendar: calendar)), kỳ \(LedgerFormat.maskedAmount)"
                }
                return "\(stateDisplay.text), \(LedgerFormat.maskedAmount) kỳ"
            }
            let nextPeriod = min(plan.months, credit.paidPeriods + 1)
            if let due = credit.status.due, case .toPay = credit.status.state {
                let prefix = credit.kind == .lent ? "Hẹn" : "Hạn"
                return "\(prefix) \(LedgerFormat.dayMonth(due, calendar: calendar)), kỳ \(nextPeriod)/\(plan.months)"
            }
            return "\(stateDisplay.text), \(credit.paidPeriods)/\(plan.months) kỳ"
        }
        if let overLimitFragment {
            return "\(stateDisplay.text), \(overLimitFragment)"
        }
        return stateDisplay.text
    }

    private var secondaryTotalDebtText: String? {
        guard case .toPay(let dueAmount, _) = credit.status.state,
              credit.status.owed != dueAmount else {
            return nil
        }
        let label = credit.kind == .lent ? "Tổng" : "Tổng nợ"
        return "\(label) \(CreditFormat.owedPlainText(credit.status.owed))"
    }

    private var subtitleColor: Color {
        if stateDisplay.isOverdue || isOverLimit {
            return LedgerColors.moneyOut
        }
        return LedgerColors.secondaryText
    }

    private var amountText: String {
        switch credit.status.state {
        case .toPay(let amount, _):
            return LedgerFormat.displayPlainAmount(amount)
        case .open:
            return CreditFormat.owedPlainText(credit.status.owed)
        case .nothingDue, .settled, .notYet:
            if credit.status.owed < 0 {
                return CreditFormat.owedPlainText(credit.status.owed)
            }
            return LedgerFormat.displayPlainAmount(credit.status.owed)
        }
    }

    private var amountColor: Color {
        switch credit.status.state {
        case .toPay, .open:
            return .primary
        case .nothingDue, .settled, .notYet:
            return LedgerColors.secondaryText
        }
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: onOpen) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: credit.name)
                                .font(AppFont.rowTitle)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(verbatim: subtitleText)
                                .font(AppFont.label)
                                .monospacedDigit()
                                .foregroundStyle(subtitleColor)
                                .fixedSize(horizontal: false, vertical: true)

                            AmountText(value: amountText)
                                .font(AppFont.strong)
                                .foregroundStyle(amountColor)

                            if let secondaryTotalDebtText {
                                Text(verbatim: secondaryTotalDebtText)
                                    .font(AppFont.label)
                                    .monospacedDigit()
                                    .foregroundStyle(LedgerColors.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(voiceOverLabel)
                    .accessibilityHint("Chạm để xem chi tiết")

                    if (CreditFormat.amountToPayNow(for: credit) ?? 0) > 0 {
                        payActionButton
                    }
                }
                .padding(.vertical, 10)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    Button(action: onOpen) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: credit.name)
                                    .font(AppFont.rowTitle)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(verbatim: subtitleText)
                                    .font(AppFont.label)
                                    .monospacedDigit()
                                    .foregroundStyle(subtitleColor)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .trailing, spacing: 2) {
                                AmountText(value: amountText)
                                    .font(AppFont.strong)
                                    .foregroundStyle(amountColor)

                                if let secondaryTotalDebtText {
                                    Text(verbatim: secondaryTotalDebtText)
                                        .font(AppFont.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(LedgerColors.secondaryText)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                            }
                            .layoutPriority(1)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(voiceOverLabel)
                    .accessibilityHint("Chạm để xem chi tiết")

                    if (CreditFormat.amountToPayNow(for: credit) ?? 0) > 0 {
                        payActionButton
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var payActionButton: some View {
        Button(action: onPay) {
            Text(CreditFormat.actionVerb(for: credit.kind))
                .font(AppFont.labelMedium)
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    LedgerColors.controlFill,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
        .accessibilityLabel("\(CreditFormat.actionVerb(for: credit.kind)) cho \(credit.name)")
    }

    private var voiceOverLabel: String {
        var parts = [credit.name, stateDisplay.spoken]
        if let amount = CreditFormat.amountToPayNow(for: credit), amount > 0 {
            parts.append("\(CreditFormat.dueLabel(for: credit.kind)) \(LedgerFormat.displayAmount(amount))")
            if credit.status.owed != amount {
                let label = credit.kind == .lent ? "tổng cho vay" : "tổng nợ"
                parts.append("\(label) \(CreditFormat.owedText(credit.status.owed))")
            }
        } else {
            parts.append(CreditFormat.owedText(credit.status.owed))
        }
        if let plan = credit.plan, plan.months > 0 {
            if LedgerFormat.hidesAmounts {
                parts.append("số kỳ trả góp đã ẩn")
            } else {
                parts.append("đã trả \(credit.paidPeriods) trên \(plan.months) kỳ")
            }
        }
        if isOverLimit, let limit = credit.limit {
            parts.append("vượt hạn mức \(LedgerFormat.displayAmount(credit.status.owed - limit))")
        }
        return LedgerFormat.spoken(parts.joined(separator: ", ") + ".")
    }
}
