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
    @State private var confirmingSettlement = false
    @State private var manuallySettled = false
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
                explicitTransfer: presentation.transfer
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
                }
            )
        }
        .sheet(isPresented: $showingEditInstallment) {
            InstallmentCalculatorSheet(
                editingID: creditID,
                demoPrefill: false
            )
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .sensoryFeedback(.success, trigger: settleFeedbackCount)
        .holdsSync(while: confirmingDelete || confirmingSettlement)
        .onLedgerRefresh { reload() }
    }

    private func detailList(for credit: CreditSnapshot, calendar: Calendar) -> some View {
        List {
            CreditDetailHeader(credit: credit, calendar: calendar)
                .listRowInsets(EdgeInsets(top: 12, leading: 20, bottom: 16, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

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
                        .font(AppFont.rowTitle)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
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
                    Text("Các giao dịch đã ghi vẫn được giữ lại và không còn liên kết với khoản tín dụng này.")
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(LedgerColors.canvas)
        .readableColumn()
        .clearsBottomBar()
    }

    private func dueAndActionsSection(for credit: CreditSnapshot, calendar: Calendar) -> some View {
        let stateDisplay = CreditFormat.stateDisplay(for: credit, calendar: calendar)
        let dueAmount = CreditFormat.amountToPayNow(for: credit) ?? 0
        let canMarkSettled = !credit.isDone
            && credit.status.statementKey != nil
            && credit.status.state != .settled
            && credit.status.state != .notYet

        return Section {
            VStack(alignment: .leading, spacing: 6) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CreditFormat.dueLabel(for: credit.kind))
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                        AmountText(value: LedgerFormat.displayPlainAmount(dueAmount))
                            .font(AppFont.heading)
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: dueAmount)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(CreditFormat.dueLabel(for: credit.kind))
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                        Spacer(minLength: 8)
                        AmountText(value: LedgerFormat.displayPlainAmount(dueAmount))
                            .font(AppFont.heading)
                            .foregroundStyle(.primary)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: dueAmount)
                    }
                }

                Text(verbatim: dueDateLine(for: credit, stateDisplay: stateDisplay, calendar: calendar))
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(stateDisplay.isOverdue ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(LedgerFormat.spoken("\(CreditFormat.dueLabel(for: credit.kind)) \(LedgerFormat.displayAmount(dueAmount)), \(dueDateLine(for: credit, stateDisplay: stateDisplay, calendar: calendar))."))
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)

            actionButtonsRow(for: credit)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 12, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)

            if credit.kind == .card {
                CardScreenshotButton(card: .credit(creditID))
            }
            if manuallySettled {
                let title = credit.kind == .lent ? "Bỏ đánh dấu đã thu kỳ này" : "Bỏ đánh dấu đã trả kỳ này"
                CardActionRow(title: title, symbol: "arrow.uturn.backward") {
                    markSettled(undo: true)
                }
            } else if canMarkSettled {
                let title = CreditFormat.settleButtonTitle(for: credit.kind)
                CardActionRow(title: title, symbol: "checkmark.circle") {
                    confirmingSettlement = true
                }
                .confirmationDialog(title + "?", isPresented: $confirmingSettlement, titleVisibility: .visible) {
                    Button("Đánh dấu") { markSettled() }
                    Button("Hủy", role: .cancel) {}
                } message: {
                    Text("Không ghi giao dịch. Số nợ giữ nguyên. Máy sẽ ngừng nhắc kỳ này.")
                }
            }
        }
    }

    @ViewBuilder
    private func actionButtonsRow(for credit: CreditSnapshot) -> some View {
        let primaryTransfer: Transfer = credit.kind == .lent ? .collect : .payDebt
        let secondaryTitle = CreditFormat.addMoreButtonTitle(for: credit.kind)
        let secondaryTransfer: Transfer = credit.kind == .lent ? .lend : .borrow

        if dynamicTypeSize.isAccessibilitySize || secondaryTitle == nil {
            VStack(spacing: 10) {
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
                    .symbolVariant(.none)
                    .font(AppFont.labelStrong)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(AppFont.strong)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(LedgerColors.onAccent)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                LedgerColors.action,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
    }

    private func secondaryActionButton(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .symbolVariant(.none)
                    .font(AppFont.labelStrong)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(AppFont.strong)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.9))
    }

    private func scheduleSection(
        credit: CreditSnapshot,
        plan: InstallmentPlan,
        result: InstallmentResult
    ) -> some View {
        Section {
            Group {
                if LedgerFormat.hidesAmounts {
                    Text(verbatim: "Lịch trả góp (\(LedgerFormat.maskedAmount) kỳ)")
                        .accessibilityLabel("Lịch trả góp, số kỳ đã ẩn")
                } else {
                    DisclosureGroup("Lịch trả góp (\(credit.paidPeriods)/\(plan.months) kỳ)", isExpanded: $showSchedule) {
                        ForEach(result.periods, id: \.number) { period in
                            InstallmentPeriodRow(period: period, isPaid: period.number <= credit.paidPeriods)
                                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                                .listRowSeparatorTint(LedgerColors.separator)
                                .listRowBackground(LedgerColors.canvas)
                        }
                    }
                }
            }
            .font(AppFont.rowTitle)
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
            .listRowSeparatorTint(LedgerColors.separator)
            .listRowBackground(LedgerColors.canvas)
        }
    }

    private func infoSection(for credit: CreditSnapshot, calendar: Calendar) -> some View {
        let trimmedNote = credit.note.trimmingCharacters(in: .whitespacesAndNewlines)

        return Section {
            infoRow(label: "Loại", value: CreditFormat.kindTitle(credit.kind))

            infoRow(label: "Lịch", value: CreditFormat.scheduleSummary(credit.schedule, calendar: calendar))

            if let limit = credit.limit, limit > 0 {
                let limitText = LedgerFormat.displayPlainAmount(limit)
                infoRow(label: "Hạn mức", value: limitText)
                    .accessibilityValue(LedgerFormat.spoken(LedgerFormat.displayAmount(limit)))
            }

            if let installment = credit.installment, installment > 0 {
                let installmentText = LedgerFormat.displayPlainAmount(installment)
                infoRow(
                    label: credit.kind == .lent ? "Thu mỗi tháng" : "Trả mỗi tháng",
                    value: installmentText
                )
                .accessibilityValue(LedgerFormat.spoken(LedgerFormat.displayAmount(installment)))
            }

            if credit.kind == .loan {
                infoRow(
                    label: "Tính vào chi tiêu",
                    value: credit.paymentsAreSpending ? "Tính mỗi kỳ trả" : "Đã ghi lúc mua"
                )
            }

            if credit.remindersOn, let draftDetails {
                infoRow(
                    label: "Nhắc nhở",
                    value: CreditFormat.remindersSummary(
                        daysBefore: draftDetails.daysBefore,
                        hour: draftDetails.hour,
                        minute: draftDetails.minute
                    )
                )
            } else {
                infoRow(label: "Nhắc nhở", value: credit.remindersOn ? "Đang bật" : "Đang tắt")
            }

            if !trimmedNote.isEmpty {
                let displayNote = LedgerFormat.displayNote(trimmedNote)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ghi chú")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                    Text(verbatim: displayNote)
                        .font(AppFont.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(LedgerFormat.spoken(displayNote))
                }
                .padding(.vertical, 2)
                .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        } header: {
            Text("Thông tin")
                .font(AppFont.sectionHeading)
                .foregroundStyle(LedgerColors.accent)
                .textCase(nil)
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
                .font(AppFont.body)
                .monospacedDigit()
                .foregroundStyle(.primary)
                .valueAlignment()
        } label: {
            Text(verbatim: label)
                .font(AppFont.body)
                .foregroundStyle(LedgerColors.secondaryText)
        }
        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }

    private func movementsSection(calendar: Calendar) -> some View {
        Section {
            if entries.isEmpty {
                Text("Chưa có giao dịch nào.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
            } else {
                ForEach(entries) { entry in
                    NavigationLink(value: CreditRoute.transaction(entry)) {
                        TransactionRow(snapshot: entry, calendar: calendar, showsDate: true)
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }
            }
        } header: {
            Text("Lịch sử giao dịch")
                .font(AppFont.sectionHeading)
                .foregroundStyle(LedgerColors.accent)
                .textCase(nil)
        }
    }

    private func dueDateLine(
        for credit: CreditSnapshot,
        stateDisplay: CreditFormat.StateDisplay,
        calendar: Calendar
    ) -> String {
        if let due = credit.status.due, case .toPay(_, let daysLeft) = credit.status.state, daysLeft < 0 {
            return "Hạn \(LedgerFormat.dayMonthYear(due, calendar: calendar)), \(stateDisplay.text)"
        }
        return stateDisplay.text
    }

    @MainActor
    private func reload() {
        do {
            let all = try CreditStore.load(in: context)
            if let found = all.first(where: { $0.id == creditID }) {
                credit = found
                let stored = try CreditStore.find(creditID, in: context)
                manuallySettled = found.status.statementKey != nil && stored.settledStatement == found.status.statementKey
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
    private func markSettled(undo: Bool = false) {
        do {
            guard let key = credit?.status.statementKey else { throw CreditError.schedule }
            try CreditStore.markSettled(id: creditID, statement: key, undo: undo, in: context)
            reload()
            settleFeedbackCount += 1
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

private struct CreditDetailHeader: View {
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
                    .symbolVariant(.none)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: CreditFormat.kindShortTitle(credit.kind))
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }

            VStack(alignment: .leading, spacing: 4) {
                AmountText(value: heroAmount, smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(.primary)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: heroAmount)

                Text(verbatim: heroLabel)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }

            if credit.kind == .card, let limit = credit.limit, limit > 0 {
                let hides = LedgerFormat.hidesAmounts
                let used = max(Int64(0), credit.status.owed)
                let available = max(Int64(0), limit - used)
                let ratio = min(1.0, max(0.0, CGFloat(used) / CGFloat(limit)))
                let overLimit = used > limit

                VStack(alignment: .leading, spacing: 6) {
                    if hides {
                        Capsule()
                            .fill(LedgerColors.controlFill)
                            .frame(height: 5)
                            .accessibilityHidden(true)
                    } else {
                        GeometryReader { proxy in
                            let width = barFilled ? proxy.size.width * ratio : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(LedgerColors.controlFill)
                                Capsule()
                                    .fill(overLimit ? LedgerColors.moneyOut : LedgerColors.accent)
                                    .frame(width: min(proxy.size.width, max(ratio > 0 && barFilled ? 4 : 0, width)))
                            }
                        }
                        .frame(height: 5)
                        .accessibilityHidden(true)
                    }

                    Text(verbatim: overLimit
                         ? "Vượt hạn mức \(LedgerFormat.displayPlainAmount(used - limit))"
                         : "Còn dùng được \(LedgerFormat.displayPlainAmount(available))")
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(overLimit ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let plan = credit.plan, plan.months > 0 {
                let hides = LedgerFormat.hidesAmounts
                let totalMonths = max(1, plan.months)
                let paid = min(totalMonths, max(0, credit.paidPeriods))

                VStack(alignment: .leading, spacing: 6) {
                    if hides {
                        Capsule()
                            .fill(LedgerColors.controlFill)
                            .frame(height: 5)
                            .accessibilityHidden(true)
                    } else if totalMonths <= 24 {
                        HStack(spacing: 3) {
                            ForEach(0..<totalMonths, id: \.self) { index in
                                Capsule()
                                    .fill(index < paid && barFilled
                                          ? LedgerColors.accent
                                          : LedgerColors.controlFill)
                                    .frame(maxWidth: .infinity, minHeight: 5, maxHeight: 5)
                            }
                        }
                        .accessibilityHidden(true)
                    } else {
                        let ratio = CGFloat(paid) / CGFloat(totalMonths)
                        GeometryReader { proxy in
                            let width = barFilled ? proxy.size.width * ratio : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(LedgerColors.controlFill)
                                Capsule()
                                    .fill(LedgerColors.accent)
                                    .frame(width: min(proxy.size.width, max(ratio > 0 && barFilled ? 4 : 0, width)))
                            }
                        }
                        .frame(height: 5)
                        .accessibilityHidden(true)
                    }

                    Text(verbatim: hides ? "\(LedgerFormat.maskedAmount) kỳ" : "\(paid)/\(totalMonths) kỳ")
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.secondaryText)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(voiceOverLabel)
        .onAppear {
            guard !barFilled else { return }
            if reduceMotion {
                barFilled = true
            } else {
                withAnimation(.easeOut(duration: 0.28)) {
                    barFilled = true
                }
            }
        }
    }

    private var voiceOverLabel: String {
        var parts = [
            credit.name,
            "\(heroLabel) \(heroAmount)",
            stateDisplay.spoken
        ]
        if credit.kind == .card, let limit = credit.limit, limit > 0 {
            let used = max(Int64(0), credit.status.owed)
            let available = max(Int64(0), limit - used)
            if used > limit {
                parts.append("vượt hạn mức \(LedgerFormat.displayAmount(used - limit))")
            } else {
                parts.append("còn dùng được \(LedgerFormat.displayAmount(available))")
            }
        }
        if let plan = credit.plan, plan.months > 0 {
            let totalMonths = max(1, plan.months)
            let paid = min(totalMonths, max(0, credit.paidPeriods))
            if LedgerFormat.hidesAmounts {
                parts.append("số kỳ trả góp đã ẩn")
            } else {
                parts.append("đã trả \(paid) trên \(totalMonths) kỳ")
            }
        }
        return LedgerFormat.spoken(parts.joined(separator: ", ") + ".")
    }
}

struct InstallmentPeriodRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let period: InstallmentPeriod
    var isPaid: Bool = false
    var allowsMasking: Bool = true

    private var isMasked: Bool {
        allowsMasking && LedgerFormat.hidesAmounts
    }

    private func formatPlain(_ value: Int64) -> String {
        allowsMasking ? LedgerFormat.displayPlainAmount(value) : LedgerFormat.plainAmount(value)
    }

    private func formatSpoken(_ value: Int64) -> String {
        allowsMasking ? LedgerFormat.displayAmount(value) : LedgerFormat.unsignedAmount(value)
    }

    private var breakdownText: String {
        var parts = [
            "Gốc \(formatPlain(period.principal))",
            "Lãi \(formatPlain(period.interest))"
        ]
        if period.fee > 0 {
            parts.append("Phí \(formatPlain(period.fee))")
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        let showPaid = isPaid && !isMasked
        let periodSpoken = isMasked ? "Kỳ đã ẩn" : "Kỳ \(period.number)\(isPaid ? ", đã trả" : "")"

        VStack(alignment: .leading, spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    periodTitle
                    AmountText(value: formatPlain(period.payment))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(showPaid ? LedgerColors.secondaryText : .primary)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    periodTitle
                    Spacer(minLength: 8)
                    AmountText(value: formatPlain(period.payment))
                        .font(AppFont.tableStrong)
                        .foregroundStyle(showPaid ? LedgerColors.secondaryText : .primary)
                }
            }

            Text(verbatim: breakdownText)
                .font(AppFont.caption)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            Text(verbatim: "Còn lại \(formatPlain(period.remaining))")
                .font(AppFont.caption)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken("\(periodSpoken), thanh toán \(formatSpoken(period.payment)), \(breakdownText), còn lại \(formatSpoken(period.remaining))."))
    }

    private var periodTitle: some View {
        let showPaid = isPaid && !isMasked
        return HStack(spacing: 6) {
            if showPaid {
                Image(systemName: "checkmark.circle")
                    .symbolVariant(.none)
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.moneyIn)
                    .accessibilityHidden(true)
            }
            Text(verbatim: isMasked ? "Kỳ \(LedgerFormat.maskedAmount)" : "Kỳ \(period.number)")
                .font(AppFont.tableStrong)
                .foregroundStyle(showPaid ? LedgerColors.secondaryText : .primary)
        }
    }
}

struct CardActionRow: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .symbolVariant(.none)
                    .font(AppFont.body)
                    .accessibilityHidden(true)
                Text(title)
                    .font(AppFont.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }
}
