import CashCore
import SwiftData
import SwiftUI

struct CreditDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let creditID: PersistentIdentifier
    let initialSnapshot: CreditSnapshot?

    @State private var credit: CreditSnapshot?
    @State private var draftDetails: CreditDraft?
    @State private var entries: [NoticeSnapshot] = []
    @State private var showSchedule = false
    @State private var payPresentation: CreditPayPresentation?
    @State private var showingEditForm = false
    @State private var showingEditInstallment = false
    @State private var confirmingDelete = false
    @State private var errorMessage: String?
    @State private var settleFeedbackCount = 0

    init(creditID: PersistentIdentifier, initialSnapshot: CreditSnapshot? = nil) {
        self.creditID = creditID
        self.initialSnapshot = initialSnapshot
        _credit = State(initialValue: initialSnapshot)
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        let calendar = LedgerFormat.calendar

        Group {
            if let credit {
                detailList(for: credit, calendar: calendar)
            } else {
                ContentUnavailableView(
                    "Không tìm thấy khoản này",
                    systemImage: "creditcard"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LedgerColors.canvas.ignoresSafeArea())
            }
        }
        .navigationTitle(credit?.name ?? "Chi tiết")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let credit {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Sửa") {
                        if credit.plan != nil {
                            showingEditInstallment = true
                        } else {
                            showingEditForm = true
                        }
                    }
                }
            }
        }
        .sheet(item: $payPresentation) { presentation in
            CreditPaySheet(
                credit: presentation.credit,
                explicitTransfer: presentation.transfer,
                onSaved: {
                    reload()
                }
            )
        }
        .sheet(isPresented: $showingEditForm) {
            CreditFormSheet(
                editingID: creditID,
                initialKind: credit?.kind,
                onOpenInstallment: {
                    showingEditForm = false
                    Task { @MainActor in
                        showingEditInstallment = true
                    }
                },
                onSaved: {
                    reload()
                }
            )
        }
        .sheet(isPresented: $showingEditInstallment) {
            InstallmentCalculatorSheet(
                editingID: creditID,
                demoPrefill: false,
                onSaved: {
                    reload()
                }
            )
        }
        .confirmationDialog(
            "Xóa khoản này?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Xóa", role: .destructive) {
                deleteCredit()
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Các giao dịch đã ghi vẫn được giữ lại và tiếp tục không tính vào chi tiêu.")
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sensoryFeedback(.success, trigger: settleFeedbackCount)
        .onAppear {
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: CreditStore.didChange)) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in
            reload()
        }
    }

    private func detailList(for credit: CreditSnapshot, calendar: Calendar) -> some View {
        List {
            Section {
                CreditDetailHeaderNote(credit: credit, calendar: calendar)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            dueAndActionsSection(for: credit, calendar: calendar)

            if let plan = credit.plan, case .success(let result) = plan.result() {
                scheduleSection(credit: credit, plan: plan, result: result)
            }

            infoSection(for: credit, calendar: calendar)

            movementsSection(calendar: calendar)

            Section {
                Button(role: .destructive) {
                    confirmingDelete = true
                } label: {
                    Text("Xóa khoản này")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .listRowBackground(LedgerColors.surface)
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(12)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
    }

    private func dueAndActionsSection(for credit: CreditSnapshot, calendar: Calendar) -> some View {
        let stateDisplay = CreditFormat.stateDisplay(for: credit, calendar: calendar)
        let dueAmount = CreditFormat.amountToPayNow(for: credit) ?? 0
        let canMarkSettled = !credit.isDone
            && credit.status.statementKey != nil
            && credit.status.state != .settled
            && credit.status.state != .notYet

        return Section {
            VStack(alignment: .leading, spacing: 10) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(CreditFormat.dueLabel(for: credit.kind))
                            .font(AppFont.labelStrong)
                            .foregroundStyle(.secondary)
                        AmountText(value: LedgerFormat.displayAmount(dueAmount))
                            .font(AppFont.subtotal)
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: dueAmount)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(CreditFormat.dueLabel(for: credit.kind))
                            .font(AppFont.strong)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        AmountText(value: LedgerFormat.displayAmount(dueAmount))
                            .font(AppFont.subtotal)
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: dueAmount)
                    }
                }

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let symbol = stateDisplay.symbol {
                        Image(systemName: symbol)
                            .font(AppFont.label)
                            .foregroundStyle(stateDisplay.isUrgent ? LedgerColors.attention : LedgerColors.moneyIn)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: dueDateLine(for: credit, stateDisplay: stateDisplay, calendar: calendar))
                        .font(AppFont.labelMedium)
                        .foregroundStyle(stateDisplay.isUrgent ? LedgerColors.attention : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LedgerFormat.spoken("\(CreditFormat.dueLabel(for: credit.kind)) \(LedgerFormat.displayAmount(dueAmount)), \(dueDateLine(for: credit, stateDisplay: stateDisplay, calendar: calendar))."))

            actionButtonsRow(for: credit)
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

            if canMarkSettled {
                Button {
                    markSettled()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.accent)
                            .accessibilityHidden(true)
                        Text(CreditFormat.settleButtonTitle(for: credit.kind))
                            .font(AppFont.strong)
                            .foregroundStyle(LedgerColors.accent)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listRowBackground(LedgerColors.surface)
    }

    @ViewBuilder
    private func actionButtonsRow(for credit: CreditSnapshot) -> some View {
        let primaryTransfer: Transfer = credit.kind == .lent ? .collect : .payDebt
        let secondaryTitle = CreditFormat.addMoreButtonTitle(for: credit.kind)
        let secondaryTransfer: Transfer = credit.kind == .lent ? .lend : .borrow

        if dynamicTypeSize.isAccessibilitySize || secondaryTitle == nil {
            VStack(spacing: 8) {
                primaryActionButton(
                    title: CreditFormat.paymentButtonTitle(for: credit.kind),
                    symbol: "arrow.left.arrow.right"
                ) {
                    payPresentation = CreditPayPresentation(credit: credit, transfer: primaryTransfer)
                }
                if let secondaryTitle {
                    secondaryActionButton(
                        title: secondaryTitle,
                        symbol: "plus"
                    ) {
                        payPresentation = CreditPayPresentation(credit: credit, transfer: secondaryTransfer)
                    }
                }
            }
        } else {
            HStack(spacing: 10) {
                primaryActionButton(
                    title: CreditFormat.paymentButtonTitle(for: credit.kind),
                    symbol: "arrow.left.arrow.right"
                ) {
                    payPresentation = CreditPayPresentation(credit: credit, transfer: primaryTransfer)
                }
                if let secondaryTitle {
                    secondaryActionButton(
                        title: secondaryTitle,
                        symbol: "plus"
                    ) {
                        payPresentation = CreditPayPresentation(credit: credit, transfer: secondaryTransfer)
                    }
                }
            }
        }
    }

    private func primaryActionButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(AppFont.labelStrong)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(AppFont.strong)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(LedgerColors.onAccent)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(
                LedgerColors.action,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
    }

    private func secondaryActionButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(AppFont.labelStrong)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(AppFont.strong)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(LedgerColors.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(
                LedgerColors.accent.opacity(0.14),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
    }

    private func scheduleSection(
        credit: CreditSnapshot,
        plan: InstallmentPlan,
        result: InstallmentResult
    ) -> some View {
        Section {
            DisclosureGroup(
                "Lịch trả góp (\(credit.paidPeriods)/\(plan.months) kỳ)",
                isExpanded: $showSchedule
            ) {
                ForEach(result.periods, id: \.number) { period in
                    let isPaid = period.number <= credit.paidPeriods
                    InstallmentPeriodRow(period: period, isPaid: isPaid)
                }
            }
        }
        .listRowBackground(LedgerColors.surface)
    }

    private func infoSection(for credit: CreditSnapshot, calendar: Calendar) -> some View {
        let trimmedNote = credit.note.trimmingCharacters(in: .whitespacesAndNewlines)

        return Section {
            LabeledContent("Loại", value: CreditFormat.kindTitle(credit.kind))

            LabeledContent("Lịch", value: CreditFormat.scheduleSummary(credit.schedule, calendar: calendar))

            if let limit = credit.limit, limit > 0 {
                let limitText = LedgerFormat.displayAmount(limit)
                LabeledContent("Hạn mức", value: limitText)
                    .accessibilityValue(LedgerFormat.spoken(limitText))
            }

            if let installment = credit.installment, installment > 0 {
                let installmentText = LedgerFormat.displayAmount(installment)
                LabeledContent(
                    credit.kind == .lent ? "Thu mỗi tháng" : "Trả mỗi tháng",
                    value: installmentText
                )
                .accessibilityValue(LedgerFormat.spoken(installmentText))
            }

            if credit.kind == .loan {
                LabeledContent(
                    "Tính vào chi tiêu",
                    value: credit.paymentsAreSpending ? "Tính mỗi kỳ trả" : "Đã ghi lúc mua"
                )
            }

            if credit.remindersOn, let draftDetails {
                LabeledContent(
                    "Nhắc nhở",
                    value: CreditFormat.remindersSummary(
                        daysBefore: draftDetails.daysBefore,
                        hour: draftDetails.hour,
                        minute: draftDetails.minute
                    )
                )
            } else {
                LabeledContent("Nhắc nhở", value: credit.remindersOn ? "Đang bật" : "Đang tắt")
            }

            if !trimmedNote.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ghi chú")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                    Text(verbatim: trimmedNote)
                        .font(AppFont.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("Thông tin")
                .font(AppFont.labelStrong)
                .textCase(nil)
        }
        .listRowBackground(LedgerColors.surface)
    }

    private func movementsSection(calendar: Calendar) -> some View {
        Section {
            if entries.isEmpty {
                Text("Chưa có giao dịch nào.")
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ForEach(entries) { entry in
                    NavigationLink(value: CreditRoute.transaction(entry)) {
                        TransactionRow(snapshot: entry, calendar: calendar, showsDate: true)
                    }
                }
            }
        } header: {
            Text("Lịch sử giao dịch")
                .font(AppFont.labelStrong)
                .textCase(nil)
        }
        .listRowBackground(LedgerColors.surface)
    }

    private func dueDateLine(
        for credit: CreditSnapshot,
        stateDisplay: CreditFormat.StateDisplay,
        calendar: Calendar
    ) -> String {
        if let due = credit.status.due, case .toPay(_, let daysLeft) = credit.status.state, daysLeft < 0 {
            return "Hạn \(LedgerFormat.dayMonthYear(due, calendar: calendar)) · \(stateDisplay.text)"
        }
        return stateDisplay.text
    }

    @MainActor
    private func reload() {
        do {
            let all = try CreditStore.load(in: context)
            if let found = all.first(where: { $0.id == creditID }) {
                credit = found
                draftDetails = try? CreditStore.draft(for: creditID, in: context)
                entries = try CreditStore.entries(of: creditID, in: context)
            } else {
                credit = nil
                entries = []
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func markSettled() {
        do {
            try CreditStore.markSettled(id: creditID, in: context)
            settleFeedbackCount += 1
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteCredit() {
        do {
            try CreditStore.delete(id: creditID, in: context)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CreditDetailHeaderNote: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let credit: CreditSnapshot
    let calendar: Calendar

    @State private var barFilled = false

    private var stateDisplay: CreditFormat.StateDisplay {
        CreditFormat.stateDisplay(for: credit, calendar: calendar)
    }

    private var heroLabel: String {
        if credit.status.owed < 0 {
            return "Dư có"
        }
        return credit.kind == .lent ? "Đang cho vay" : "Tổng nợ"
    }

    private var heroAmount: String {
        if credit.status.owed < 0 {
            return CreditFormat.magnitude(credit.status.owed)
        }
        return LedgerFormat.displayAmount(credit.status.owed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: CreditFormat.kindSymbol(credit.kind))
                    .font(AppFont.labelStrong)
                    .foregroundStyle(LedgerColors.onNote)
                    .accessibilityHidden(true)
                Text(verbatim: CreditFormat.kindShortTitle(credit.kind))
                    .font(AppFont.labelMedium)
                    .foregroundStyle(LedgerColors.onNote)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: heroLabel)
                    .font(AppFont.labelMedium)
                    .foregroundStyle(LedgerColors.onNote)

                AmountText(value: heroAmount)
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: heroAmount)
            }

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
                .background(LedgerColors.surface, in: Capsule())
            }

            if credit.kind == .card, let limit = credit.limit, limit > 0 {
                let used = max(Int64(0), credit.status.owed)
                let available = max(Int64(0), limit - used)
                let ratio = min(1.0, max(0.0, CGFloat(used) / CGFloat(limit)))
                VStack(alignment: .leading, spacing: 5) {
                    GeometryReader { proxy in
                        let width = barFilled ? proxy.size.width * ratio : 0
                        ZStack(alignment: .leading) {
                            Capsule().fill(LedgerColors.onNote.opacity(0.28))
                            Capsule()
                                .fill(LedgerColors.onNote)
                                .frame(width: min(proxy.size.width, max(ratio > 0 && barFilled ? 4 : 0, width)))
                        }
                    }
                    .frame(height: 5)
                    .accessibilityHidden(true)

                    Text(verbatim: used > limit
                         ? "Vượt hạn mức \(LedgerFormat.displayAmount(used - limit))"
                         : "Còn dùng được \(LedgerFormat.displayAmount(available))")
                        .font(AppFont.captionStrong)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.onNote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let plan = credit.plan, plan.months > 0 {
                let totalMonths = max(1, plan.months)
                let paid = min(totalMonths, max(0, credit.paidPeriods))
                VStack(alignment: .leading, spacing: 5) {
                    if totalMonths <= 24 {
                        HStack(spacing: 3) {
                            ForEach(0..<totalMonths, id: \.self) { index in
                                Capsule()
                                    .fill(index < paid && barFilled
                                          ? LedgerColors.onNote
                                          : LedgerColors.onNote.opacity(0.28))
                                    .frame(maxWidth: .infinity, minHeight: 5, maxHeight: 5)
                            }
                        }
                        .accessibilityHidden(true)
                    } else {
                        let ratio = CGFloat(paid) / CGFloat(totalMonths)
                        GeometryReader { proxy in
                            let width = barFilled ? proxy.size.width * ratio : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(LedgerColors.onNote.opacity(0.28))
                                Capsule()
                                    .fill(LedgerColors.onNote)
                                    .frame(width: min(proxy.size.width, max(ratio > 0 && barFilled ? 4 : 0, width)))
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
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LedgerColors.note(credit.colorIndex)
                GuillochePattern(colorIndex: credit.colorIndex)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: LedgerColors.noteShadow, radius: 5, x: 0, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken("\(credit.name), \(heroLabel) \(heroAmount), \(stateDisplay.spoken)."))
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
}

struct InstallmentPeriodRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let period: InstallmentPeriod
    var isPaid: Bool = false
    var allowsMasking: Bool = true

    private func formatAmount(_ value: Int64) -> String {
        allowsMasking ? LedgerFormat.displayAmount(value) : LedgerFormat.unsignedAmount(value)
    }

    private var breakdownText: String {
        var parts = [
            "Gốc \(formatAmount(period.principal))",
            "Lãi \(formatAmount(period.interest))"
        ]
        if period.fee > 0 {
            parts.append("Phí \(formatAmount(period.fee))")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    periodTitle
                    AmountText(value: formatAmount(period.payment))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(isPaid ? .secondary : .primary)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    periodTitle
                    Spacer(minLength: 8)
                    AmountText(value: formatAmount(period.payment))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(isPaid ? .secondary : .primary)
                }
            }

            Text(verbatim: breakdownText)
                .font(AppFont.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: "Còn lại \(formatAmount(period.remaining))")
                .font(AppFont.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken("Kỳ \(period.number)\(isPaid ? ", đã trả" : ""), thanh toán \(formatAmount(period.payment)), \(breakdownText), còn lại \(formatAmount(period.remaining))."))
    }

    private var periodTitle: some View {
        HStack(spacing: 6) {
            if isPaid {
                Image(systemName: "checkmark.circle.fill")
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.moneyIn)
                    .accessibilityHidden(true)
            }
            Text(verbatim: "Kỳ \(period.number)")
                .font(AppFont.tableStrong)
                .foregroundStyle(isPaid ? .secondary : .primary)
        }
    }
}
