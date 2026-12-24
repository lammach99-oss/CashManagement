import CashCore
import Combine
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var credits: [CreditSnapshot] = []
    @State private var totals: CreditTotals?
    @State private var segment: CreditSegment = Self.initialSegment()
    @State private var navigationPath: [CreditRoute] = []
    @State private var showDone = false
    @State private var referenceNow = Date()
    @State private var formPresentation: CreditFormPresentation?
    @State private var payPresentation: CreditPayPresentation?
    @State private var installmentPresentation: InstallmentPresentation?
    @State private var errorMessage: String?
    #if DEBUG
    @State private var didApplyDemoScreen = false
    #endif

    private var reminders: CreditReminders { CreditReminders.shared }

    private var segmentItems: [CreditSnapshot] {
        credits.filter { segment.includes($0.kind) }
    }

    private var openItems: [CreditSnapshot] {
        segmentItems.filter { !$0.isDone }
    }

    private var doneItems: [CreditSnapshot] {
        segmentItems.filter { $0.isDone }
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        let calendar = LedgerFormat.calendar

        NavigationStack(path: $navigationPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CreditsPocketCard(totals: totals)

                    if !segmentItems.isEmpty {
                        topActionButtons
                    }

                    if reminders.isDenied {
                        remindersDeniedBanner
                    }

                    WalletSegmentedControl(
                        options: CreditSegment.allCases,
                        selection: segment,
                        title: \.title
                    ) { newSegment in
                        guard newSegment != segment else { return }
                        if reduceMotion {
                            segment = newSegment
                        } else {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                segment = newSegment
                            }
                        }
                    }

                    if openItems.isEmpty && doneItems.isEmpty {
                        emptySegmentCard
                    } else {
                        if !openItems.isEmpty {
                            VStack(spacing: 12) {
                                ForEach(openItems) { credit in
                                    CreditNoteCard(
                                        credit: credit,
                                        calendar: calendar,
                                        onOpen: {
                                            navigationPath.append(.detail(credit.id))
                                        },
                                        onPay: {
                                            payPresentation = CreditPayPresentation(credit: credit, transfer: nil)
                                        }
                                    )
                                }
                            }
                        } else {
                            Text(segment == .debts
                                 ? "Không còn khoản nợ nào đang mở."
                                 : "Không còn khoản cho vay nào đang mở.")
                                .font(AppFont.label)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 20)
                                .padding(.horizontal, 16)
                                .background(
                                    LedgerColors.surface,
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                                )
                        }

                        if !doneItems.isEmpty {
                            doneSection
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Cho vay và nợ")
            .navigationBarTitleDisplayMode(.large)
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
                        latestSnapshot: (try? NoticeSnapshotQueries.fetchRecord(id: initial.id, in: context)).map(NoticeSnapshot.init),
                        calendar: calendar,
                        onReprocess: { id in
                            try NoticeSnapshotQueries.reprocess(id: id, in: context)
                            reload(animate: true)
                        },
                        onDelete: { id in
                            try NoticeSnapshotQueries.delete(id: id, in: context)
                            reload(animate: true)
                        }
                    )
                }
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
                onSaved: {
                    reload(animate: true)
                }
            )
        }
        .sheet(item: $payPresentation) { presentation in
            CreditPaySheet(
                credit: presentation.credit,
                explicitTransfer: presentation.transfer,
                onSaved: {
                    reload(animate: true)
                }
            )
        }
        .sheet(item: $installmentPresentation) { presentation in
            InstallmentCalculatorSheet(
                editingID: presentation.editingID,
                demoPrefill: presentation.demoPrefill,
                onSaved: {
                    reload(animate: true)
                }
            )
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            reload(animate: false)
            handleOpenedCreditIfNeeded()
            Task { await reminders.refresh() }
            #if DEBUG
            applyDemoScreenIfNeeded()
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reload(animate: false)
                Task { await reminders.refresh() }
            }
        }
        .onChange(of: reminders.openedCredit) { _, _ in
            handleOpenedCreditIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: CreditStore.didChange)) { _ in
            reload(animate: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in
            reload(animate: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: AssetStore.didChange)) { _ in
            reload(animate: true)
        }
        .onReceive(Publishers.Merge3(
            NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
            NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
            NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)
        ).receive(on: DispatchQueue.main)) { _ in
            referenceNow = Date()
            reload(animate: false)
        }
    }

    @ViewBuilder
    private var topActionButtons: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                addCreditButton
                installmentButton
            }
        } else {
            HStack(spacing: 10) {
                addCreditButton
                installmentButton
            }
        }
    }

    private var addCreditButton: some View {
        Button {
            formPresentation = CreditFormPresentation(editingID: nil, initialKind: nil)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(AppFont.labelStrong)
                    .accessibilityHidden(true)
                Text("Thêm khoản")
                    .font(AppFont.strong)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(LedgerColors.onAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                LedgerColors.action,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
    }

    private var installmentButton: some View {
        Button {
            installmentPresentation = InstallmentPresentation(editingID: nil, demoPrefill: false)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "percent")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(LedgerColors.accent)
                    .accessibilityHidden(true)
                Text("Tính trả góp")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                LedgerColors.surface,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
    }

    private var remindersDeniedBanner: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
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
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var deniedLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: "bell.slash.fill")
                .font(AppFont.labelStrong)
                .foregroundStyle(LedgerColors.attention)
                .accessibilityHidden(true)
            Text("Thông báo đang tắt")
                .font(AppFont.labelMedium)
                .foregroundStyle(.primary)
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
                .foregroundStyle(LedgerColors.accent)
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptySegmentCard: some View {
        VStack(spacing: 14) {
            Image(systemName: segment == .debts ? "creditcard" : "person.2")
                .font(AppFont.hero)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text(segment == .debts
                 ? "Chưa có thẻ tín dụng, khoản vay hay trả góp nào."
                 : "Chưa có khoản cho người khác vay nào.")
                .font(AppFont.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 10) {
                addCreditButton
                installmentButton
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 32)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

    private var doneSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    showDone.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        showDone.toggle()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: "Đã xong (\(doneItems.count))")
                        .font(AppFont.strong)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Image(systemName: showDone ? "chevron.up" : "chevron.down")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đã xong, \(doneItems.count) khoản")
            .accessibilityValue(showDone ? "Đang mở" : "Đang thu gọn")
            .accessibilityHint(showDone ? "Chạm để thu gọn" : "Chạm để mở rộng")

            if showDone {
                Divider()
                    .padding(.horizontal, 16)

                ForEach(Array(doneItems.enumerated()), id: \.element.id) { index, credit in
                    Button {
                        navigationPath.append(.detail(credit.id))
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(LedgerColors.note(credit.colorIndex))
                                .frame(width: 10, height: 10)
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: credit.name)
                                    .font(AppFont.strong)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(credit.kind == .lent ? "Đã thu hết" : "Đã trả hết")
                                    .font(AppFont.label)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "chevron.right")
                                .font(AppFont.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(credit.name), \(credit.kind == .lent ? "đã thu hết" : "đã trả hết").")

                    if index < doneItems.count - 1 {
                        Divider()
                            .padding(.leading, 38)
                    }
                }
            }
        }
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    @MainActor
    private func reload(animate: Bool) {
        referenceNow = Date()
        do {
            let loadedCredits = try CreditStore.load(in: context)
            let loadedTotals = try CreditStore.totals(in: context)
            let shouldAnimate = animate && !reduceMotion && (loadedCredits != credits || loadedTotals != totals)
            if shouldAnimate {
                withAnimation(.easeOut(duration: 0.3)) {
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
    private func handleOpenedCreditIfNeeded() {
        guard let targetID = reminders.openedCredit else { return }
        reload(animate: false)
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

private struct CreditsPocketCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let totals: CreditTotals?

    private var netAmount: Int64 { totals?.net ?? 0 }
    private var debtsAmount: Int64 { totals?.debts ?? 0 }
    private var lentAmount: Int64 { totals?.lent ?? 0 }

    var body: some View {
        PocketContainer(showsShadow: false, horizontalPadding: 20, verticalPadding: 22) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tài sản sau nợ")
                            .font(AppFont.labelMedium)
                            .foregroundStyle(LedgerColors.pocketSecondary)

                        AmountText(value: LedgerFormat.balanceAmount(netAmount))
                            .font(AppFont.hero)
                            .foregroundStyle(LedgerColors.onPocket)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: netAmount)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LedgerFormat.spoken("Tài sản sau nợ là \(LedgerFormat.balanceAmount(netAmount))."))

                    PrivacyEyeButton()
                        .padding(.top, -8)
                        .padding(.trailing, -10)
                }

                secondaryFigures
                    .padding(.top, 18)
            }
        }
    }

    @ViewBuilder
    private var secondaryFigures: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                debtsColumn
                lentColumn
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    debtsColumn
                    Spacer(minLength: 12)
                    lentColumn
                }
                VStack(alignment: .leading, spacing: 12) {
                    debtsColumn
                    lentColumn
                }
            }
        }
    }

    private var debtsColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Tổng nợ")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.displayAmount(debtsAmount))
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.pocketMoneyOut)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: debtsAmount)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken("Tổng nợ là \(LedgerFormat.displayAmount(debtsAmount))."))
    }

    private var lentColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Đang cho vay")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.pocketSecondary)
            AmountText(value: LedgerFormat.displayAmount(lentAmount))
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.pocketMoneyIn)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: lentAmount)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken("Đang cho vay là \(LedgerFormat.displayAmount(lentAmount))."))
    }
}

private struct CreditNoteCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let credit: CreditSnapshot
    let calendar: Calendar
    let onOpen: () -> Void
    let onPay: () -> Void

    @State private var barFilled = false

    private var stateDisplay: CreditFormat.StateDisplay {
        CreditFormat.stateDisplay(for: credit, calendar: calendar)
    }

    private var dueAmount: Int64? {
        if case .toPay(let amount, _) = credit.status.state {
            return amount
        }
        return nil
    }

    private var mainAmountLabel: String {
        if dueAmount != nil {
            return CreditFormat.dueLabel(for: credit.kind)
        }
        if case .open = credit.status.state {
            return CreditFormat.dueLabel(for: credit.kind)
        }
        if credit.status.owed < 0 {
            return "Dư có"
        }
        return credit.kind == .lent ? "Còn phải thu" : "Tổng nợ"
    }

    private var mainAmountText: String {
        if let dueAmount {
            return LedgerFormat.displayAmount(dueAmount)
        }
        if case .open = credit.status.state {
            return CreditFormat.owedText(credit.status.owed)
        }
        if credit.status.owed < 0 {
            return LedgerFormat.displayAmount(-credit.status.owed)
        }
        return LedgerFormat.displayAmount(credit.status.owed)
    }

    private var secondaryDebtText: String? {
        guard let dueAmount else { return nil }
        let owed = credit.status.owed
        guard owed != dueAmount else { return nil }
        if owed < 0 {
            return "Dư có \(LedgerFormat.displayAmount(-owed))"
        }
        let prefix = credit.kind == .lent ? "Tổng còn lại" : "Tổng nợ"
        return "\(prefix) \(LedgerFormat.displayAmount(owed))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 10) {
                    headerSection
                    amountSection
                    if credit.kind == .card, let limit = credit.limit, limit > 0 {
                        limitBarSection(limit: limit)
                    }
                    if let plan = credit.plan, plan.months > 0 {
                        planBarSection(plan: plan)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(voiceOverSentence)
            .accessibilityHint("Chạm để xem chi tiết")

            if !credit.isDone {
                HStack {
                    Spacer(minLength: 0)
                    Button(action: onPay) {
                        Text(CreditFormat.actionVerb(for: credit.kind))
                            .font(AppFont.labelStrong)
                            .foregroundStyle(LedgerColors.onNote)
                            .padding(.horizontal, 16)
                            .frame(minWidth: 88, minHeight: 44)
                            .background(
                                Color.black.opacity(0.24),
                                in: Capsule()
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
                    .accessibilityLabel("\(CreditFormat.actionVerb(for: credit.kind)) cho \(credit.name)")
                }
                .padding(.top, -4)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LedgerColors.note(credit.colorIndex)
                GuillochePattern(colorIndex: credit.colorIndex)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: LedgerColors.noteShadow, radius: 4, x: 0, y: 2)
        .onAppear {
            guard !barFilled else { return }
            if reduceMotion {
                barFilled = true
            } else {
                withAnimation(.easeOut(duration: 0.32)) {
                    barFilled = true
                }
            }
        }
    }

    @ViewBuilder
    private var headerSection: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                titleRow
                stateBadge
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    titleRow
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.onNote.opacity(0.8))
                        .accessibilityHidden(true)
                }
                stateBadge
            }
        }
    }

    private var titleRow: some View {
        HStack(spacing: 6) {
            Image(systemName: CreditFormat.kindSymbol(credit.kind))
                .font(AppFont.labelStrong)
                .foregroundStyle(LedgerColors.onNote)
                .accessibilityHidden(true)
            Text(verbatim: credit.name)
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.onNote)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        }
    }

    @ViewBuilder
    private var stateBadge: some View {
        if stateDisplay.isUrgent {
            HStack(spacing: 5) {
                if let symbol = stateDisplay.symbol {
                    Image(systemName: symbol)
                        .font(AppFont.captionStrong)
                        .accessibilityHidden(true)
                }
                Text(verbatim: stateDisplay.text)
                    .font(AppFont.captionStrong)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(LedgerColors.attention)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                LedgerColors.surface,
                in: Capsule()
            )
        } else {
            HStack(spacing: 5) {
                if let symbol = stateDisplay.symbol {
                    Image(systemName: symbol)
                        .font(AppFont.caption)
                        .accessibilityHidden(true)
                }
                Text(verbatim: stateDisplay.text)
                    .font(AppFont.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(LedgerColors.onNote)
        }
    }

    private var amountSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: mainAmountLabel)
                .font(AppFont.caption)
                .foregroundStyle(LedgerColors.onNote)

            AmountText(value: mainAmountText)
                .font(AppFont.subtotal)
                .foregroundStyle(LedgerColors.onNote)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: mainAmountText)

            if let secondaryDebtText {
                Text(verbatim: secondaryDebtText)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.onNote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func limitBarSection(limit: Int64) -> some View {
        let used = max(Int64(0), credit.status.owed)
        let available = max(Int64(0), limit - used)
        let ratio = min(1.0, max(0.0, CGFloat(used) / CGFloat(limit)))
        let overLimit = used > limit

        return VStack(alignment: .leading, spacing: 5) {
            GeometryReader { proxy in
                let targetWidth = barFilled ? proxy.size.width * ratio : 0
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LedgerColors.onNote.opacity(0.28))
                    Capsule()
                        .fill(LedgerColors.onNote)
                        .frame(width: min(proxy.size.width, max(ratio > 0 && barFilled ? 4 : 0, targetWidth)))
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)

            HStack(spacing: 5) {
                if overLimit {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(AppFont.caption)
                        .accessibilityHidden(true)
                    Text(verbatim: "Vượt hạn mức \(LedgerFormat.displayAmount(used - limit))")
                        .font(AppFont.captionStrong)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(verbatim: "Còn dùng được \(LedgerFormat.displayAmount(available))")
                        .font(AppFont.caption)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(LedgerColors.onNote)
        }
    }

    private func planBarSection(plan: InstallmentPlan) -> some View {
        let totalMonths = max(1, plan.months)
        let paid = min(totalMonths, max(0, credit.paidPeriods))

        return VStack(alignment: .leading, spacing: 5) {
            if totalMonths <= 24 {
                HStack(spacing: 3) {
                    ForEach(0..<totalMonths, id: \.self) { index in
                        let isPaid = index < paid
                        Capsule()
                            .fill(isPaid && barFilled ? LedgerColors.onNote : LedgerColors.onNote.opacity(0.28))
                            .frame(maxWidth: .infinity, minHeight: 5, maxHeight: 5)
                    }
                }
                .accessibilityHidden(true)
            } else {
                let ratio = CGFloat(paid) / CGFloat(totalMonths)
                GeometryReader { proxy in
                    let targetWidth = barFilled ? proxy.size.width * ratio : 0
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(LedgerColors.onNote.opacity(0.28))
                        Capsule()
                            .fill(LedgerColors.onNote)
                            .frame(width: min(proxy.size.width, max(ratio > 0 && barFilled ? 4 : 0, targetWidth)))
                    }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            }

            Text(verbatim: "\(paid)/\(totalMonths) kỳ")
                .font(AppFont.captionStrong)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onNote)
        }
    }

    private var voiceOverSentence: String {
        var parts = [
            "\(CreditFormat.kindShortTitle(credit.kind)) \(credit.name)",
            stateDisplay.spoken,
            "\(mainAmountLabel) \(mainAmountText)"
        ]
        if let secondaryDebtText {
            parts.append(secondaryDebtText)
        }
        if credit.kind == .card, let limit = credit.limit, limit > 0 {
            let used = max(Int64(0), credit.status.owed)
            if used > limit {
                parts.append("vượt hạn mức \(LedgerFormat.displayAmount(used - limit))")
            } else {
                parts.append("còn dùng được \(LedgerFormat.displayAmount(limit - used))")
            }
        }
        if let plan = credit.plan, plan.months > 0 {
            parts.append("đã trả \(credit.paidPeriods) trên \(plan.months) kỳ")
        }
        return LedgerFormat.spoken(parts.joined(separator: ", ") + ".")
    }
}
