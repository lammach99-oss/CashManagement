import CashCore
import SwiftData
import SwiftUI

struct CreditFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let editingID: PersistentIdentifier?
    let initialKind: CreditKind?
    let onOpenInstallment: () -> Void
    var onSaved: @MainActor (CreditKind) -> Void = { _ in }

    @State private var chosenKind: CreditKind?
    @State private var startedWithKind = false
    @State private var priorKind: CreditKind?

    @State private var name = ""
    @State private var amountText = ""
    @State private var originalAmounts: [FormField: Int64] = [:]
    @State private var pendingWarnings: [EntryWarning] = []
    @State private var showingWarningsConfirm = false
    @State private var billText = ""
    @State private var billDue: Date?
    @State private var billSchedule: CreditSchedule?
    @State private var billUpdatedAt: Date?
    @State private var repaymentCount = 0
    @State private var confirmingRepayments = false
    @State private var initialInputs: [AnyHashable] = []
    @State private var limitText = ""
    @State private var installmentText = ""

    @State private var scheduleMode: ScheduleMode = .monthly
    @State private var dueDay = 15
    @State private var statementDay: Int = 0 // 0 means unset
    @State private var onceDate = Date()

    @State private var openingCard: CardChoice = .none
    @State private var opening = EntryDraft()
    @State private var walletCards: [AssetSnapshot] = []

    @State private var paymentsAreSpending = false
    @State private var spendingCategoryID: String?
    @State private var outgoingCategories: [SpendingCategory] = Categories.builtIn
    @State private var showingCategoryPicker = false

    @State private var remindersOn = true
    @State private var daysBefore: Set<Int> = [3, 1, 0]
    @State private var reminderHour = 9
    @State private var reminderMinute = 0

    @State private var amounts = SheetAmounts()
    @State private var note = ""
    @State private var initialNote = ""
    @State private var needsReload = false
    @State private var errorMessage: String?
    @State private var didLoad = false
    @FocusState private var focusedField: FormField?

    private enum ScheduleMode: Hashable, CaseIterable {
        case monthly
        case once
        case none

        var title: String {
            switch self {
            case .monthly: return "Hằng tháng"
            case .once: return "Một ngày"
            case .none: return "Không hẹn"
            }
        }
    }

    private enum FormField: Hashable {
        case name
        case amount
        case bill
        case limit
        case installment
        case note
    }

    private var isEditing: Bool {
        editingID != nil
    }

    private var navigationTitle: String {
        if isEditing {
            return "Sửa khoản"
        }
        guard let chosenKind else {
            return "Thêm khoản"
        }
        switch chosenKind {
        case .card: return "Thêm thẻ tín dụng"
        case .loan: return "Thêm khoản vay"
        case .lent: return "Thêm khoản cho vay"
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedAmount: Int64? {
        guard let kind = chosenKind else { return nil }
        if let originalAmount = originalAmounts[.amount], amountText == LedgerFormat.plainAmount(originalAmount) {
            return originalAmount
        }
        let allowZero = (kind == .card) || isEditing
        let trimmed = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && kind == .card {
            return 0
        }
        return CreditFormat.parseAmount(amountText, allowZero: allowZero)
    }

    private var parsedLimit: Int64? {
        let trimmed = limitText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return CreditFormat.parseAmount(trimmed, allowZero: false)
    }

    private var parsedInstallment: Int64? {
        let trimmed = installmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return CreditFormat.parseAmount(trimmed, allowZero: false)
    }

    private var showsBill: Bool {
        chosenKind == .card && billDue != nil && effectiveSchedule == billSchedule
    }

    private var inputs: [AnyHashable] {
        [name, amountText, limitText, billText, installmentText, scheduleMode, dueDay, statementDay,
         onceDate, openingCard, paymentsAreSpending, spendingCategoryID ?? "", remindersOn,
         daysBefore, reminderHour, reminderMinute, note]
    }

    private func amountError(_ field: FormField) -> String? {
        switch field {
        case .amount:
            guard !amountText.isEmpty, parsedAmount == nil else { return nil }
            return CreditFormat.amountHint(allowZero: isEditing || chosenKind == .card)
        case .bill:
            guard showsBill else { return nil }
            guard let bill = CreditFormat.parseAmount(billText) else { return CreditFormat.amountHint(allowZero: true) }
            if let debt = parsedAmount, bill > max(0, debt) { return "Số cần trả không được lớn hơn dư nợ." }
        case .limit:
            guard chosenKind == .card, !limitText.isEmpty, parsedLimit == nil else { return nil }
            return CreditFormat.amountHint(allowZero: false)
        case .installment:
            guard chosenKind != .card, scheduleMode == .monthly, !installmentText.isEmpty,
                  parsedInstallment == nil else { return nil }
            return CreditFormat.amountHint(allowZero: false)
        default: break
        }
        return nil
    }

    private var effectiveSchedule: CreditSchedule {
        guard let kind = chosenKind else { return .none }
        if kind == .card {
            return .monthly(dueDay: dueDay, statementDay: statementDay == 0 ? nil : statementDay)
        }
        switch scheduleMode {
        case .monthly:
            return .monthly(dueDay: dueDay, statementDay: nil)
        case .once:
            return .once(onceDate)
        case .none:
            return .none
        }
    }

    private var canSave: Bool {
        guard chosenKind != nil else { return false }
        guard !trimmedName.isEmpty, parsedAmount != nil else { return false }
        return amountError(.bill) == nil && amountError(.limit) == nil && amountError(.installment) == nil
    }

    var body: some View {
        NavigationStack {
            Group {
                if let kind = chosenKind {
                    formBody(for: kind)
                } else {
                    kindChooserBody
                }
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { amounts.button }
                ToolbarItem(placement: .cancellationAction) {
                    if !isEditing && !startedWithKind && chosenKind != nil {
                        Button("Quay lại") {
                            focusedField = nil
                            if reduceMotion {
                                chosenKind = nil
                            } else {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    chosenKind = nil
                                }
                            }
                        }
                    } else {
                        Button("Hủy") {
                            dismiss()
                        }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Xong") {
                        focusedField = nil
                    }
                }
            }
            .alert("Dư nợ hoặc kỳ trả đã thay đổi. Hãy mở lại để kiểm tra.", isPresented: $needsReload) {
                Button("Tải lại") {
                    didLoad = false
                    loadInitialState()
                }
                Button("Hủy", role: .cancel) {}
            }
            .sheet(isPresented: $showingCategoryPicker) {
                CategoryPickerSheet(
                    direction: .outgoing,
                    selectedID: spendingCategoryID
                ) { pickedID in
                    spendingCategoryID = pickedID
                }
            }
        }
        .onLedgerRefresh {
            walletCards = (try? EntryStore.cards(in: context)) ?? walletCards
            outgoingCategories = (try? EntryStore.categories(.outgoing, in: context)) ?? outgoingCategories
            loadInitialState()
        }
        .interactiveDismissDisabled(didLoad && inputs != initialInputs)
        .environment(amounts)
        .holdsSync()
        .presentationDetents([.large])
    }

    // MARK: - Stage 1: Kind Chooser

    private var kindChooserBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Chọn loại khoản bạn muốn theo dõi")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .padding(.bottom, 12)

                kindChoiceRow(
                    title: "Thẻ tín dụng, ví trả sau",
                    subtitle: "Theo dõi dư nợ, hạn mức và ngày đến hạn hằng tháng.",
                    symbol: "creditcard"
                ) {
                    selectNewKind(.card)
                }

                hairline

                kindChoiceRow(
                    title: "Khoản vay",
                    subtitle: "Vay ngân hàng hoặc người thân, trả một lần hay hằng tháng.",
                    symbol: "banknote"
                ) {
                    selectNewKind(.loan)
                }

                hairline

                kindChoiceRow(
                    title: "Trả góp",
                    subtitle: "Tính tiền mỗi tháng, lãi thật rồi lưu thành khoản trả góp.",
                    symbol: "percent"
                ) {
                    onOpenInstallment()
                }

                hairline

                kindChoiceRow(
                    title: "Cho người khác vay",
                    subtitle: "Ghi số tiền đã cho vay và ngày hẹn trả lại.",
                    symbol: "person.2"
                ) {
                    selectNewKind(.lent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .readableColumn()
    }

    private func kindChoiceRow(
        title: String,
        subtitle: String,
        symbol: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 12) {
                IconTile(symbol: symbol, size: 28)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: subtitle)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .symbolVariant(.none)
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(title). \(subtitle)")
    }

    // MARK: - Stage 2: Fields per Kind

    private func formBody(for kind: CreditKind) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    basicFieldsGroup(for: kind)

                    hairline

                    scheduleGroup(for: kind)

                    if !isEditing && (kind == .loan || kind == .lent) {
                        hairline
                        openingWalletGroup(for: kind)
                    }

                    if kind == .loan {
                        hairline
                        LoanSpendingQuestionCard(
                            paymentsAreSpending: $paymentsAreSpending,
                            spendingCategoryID: $spendingCategoryID,
                            categories: outgoingCategories,
                            onPickCategory: {
                                focusedField = nil
                                showingCategoryPicker = true
                            }
                        )
                    }

                    hairline

                    CreditRemindersCard(
                        remindersOn: $remindersOn,
                        daysBefore: $daysBefore,
                        hour: $reminderHour,
                        minute: $reminderMinute,
                        isScheduleNone: effectiveSchedule == .none
                    )

                    hairline

                    noteGroup

                    if let errorMessage {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "exclamationmark.circle")
                                .symbolVariant(.none)
                                .accessibilityHidden(true)
                            Text(verbatim: errorMessage)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.moneyOut)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 16)
            }
            .readableColumn()
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)

            hairline
            saveButton
                .frame(maxWidth: ReadableColumn.maxWidth)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
        }
    }

    private func basicFieldsGroup(for kind: CreditKind) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(nameLabel(for: kind))
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)

                TextField(namePlaceholder(for: kind), text: $name,
                          prompt: CreditFormat.prompt(namePlaceholder(for: kind)))
                    .font(AppFont.body)
                    .focused($focusedField, equals: .name)
                    .submitLabel(.next)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LedgerColors.controlFill,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .onChange(of: name) { _, _ in errorMessage = nil }

                if kind == .card {
                    Text("Không nhập số thẻ.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            hairline

            amountInputRow(
                title: amountLabel(for: kind),
                placeholder: kind == .card ? "0" : "Nhập số tiền",
                text: $amountText,
                field: .amount
            )

            if billDue != nil && !showsBill {
                Text("Đổi lịch sẽ xóa số cần trả của kỳ cũ.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.attention)
            }
            if showsBill {
                hairline
                amountInputRow(title: "Cần trả kỳ này", placeholder: "0", text: $billText, field: .bill)
            }

            if kind == .card {
                hairline
                amountInputRow(
                    title: "Hạn mức (không bắt buộc)",
                    placeholder: "Không đặt",
                    text: $limitText,
                    field: .limit
                )
            }
        }
    }

    @ViewBuilder
    private func scheduleGroup(for kind: CreditKind) -> some View {
        let modeOptions: [ScheduleMode] = kind == .lent
            ? [.once, .monthly, .none]
            : [.monthly, .once, .none]
        let scheduleBinding = Binding<ScheduleMode>(
            get: { scheduleMode },
            set: { newMode in
                focusedField = nil
                scheduleMode = newMode
                if newMode == .none {
                    remindersOn = false
                }
            }
        )

        VStack(alignment: .leading, spacing: 14) {
            if kind == .card {
                compactDayPickerRow(
                    title: "Ngày đến hạn",
                    selection: $dueDay,
                    includeUnset: false
                )

                hairline

                compactDayPickerRow(
                    title: "Ngày sao kê",
                    selection: $statementDay,
                    includeUnset: true
                )
            } else {
                Text(kind == .lent ? "Ngày hẹn trả" : "Lịch trả")
                    .font(AppFont.sectionHeading)
                    .foregroundStyle(.primary)

                Picker(kind == .lent ? "Ngày hẹn trả" : "Lịch trả", selection: scheduleBinding) {
                    ForEach(modeOptions, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch scheduleMode {
                case .monthly:
                    compactDayPickerRow(
                        title: kind == .lent ? "Ngày hẹn hằng tháng" : "Ngày trả hằng tháng",
                        selection: $dueDay,
                        includeUnset: false
                    )

                    hairline

                    amountInputRow(
                        title: kind == .lent ? "Thu mỗi tháng (không bắt buộc)" : "Trả mỗi tháng (không bắt buộc)",
                        placeholder: "Không đặt",
                        text: $installmentText,
                        field: .installment
                    )

                case .once:
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Ngày hẹn")
                                .font(AppFont.rowTitle)
                                .foregroundStyle(.primary)
                            DatePicker("Ngày hẹn", selection: $onceDate, displayedComponents: .date)
                                .datePickerStyle(.compact)
                                .labelsHidden()
                        }
                    } else {
                        HStack(spacing: 12) {
                            Text("Ngày hẹn")
                                .font(AppFont.rowTitle)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            DatePicker("Ngày hẹn", selection: $onceDate, displayedComponents: .date)
                                .datePickerStyle(.compact)
                                .labelsHidden()
                        }
                        .frame(minHeight: 44)
                    }

                case .none:
                    Text("Có thể thêm ngày hẹn bất cứ lúc nào khi cần nhắc nhở.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func compactDayPickerRow(
        title: String,
        selection: Binding<Int>,
        includeUnset: Bool
    ) -> some View {
        let picker = Picker(title, selection: selection) {
            if includeUnset {
                Text("Không đặt").tag(0)
            }
            ForEach(1...31, id: \.self) { day in
                Text(verbatim: "Ngày \(day)").tag(day)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                picker
                    .padding(.leading, -12)
                    .frame(minHeight: 44, alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                picker
                    .frame(minHeight: 44)
            }
        }
    }

    private func openingWalletGroup(for kind: CreditKind) -> some View {
        let direction: Direction = kind == .loan ? .incoming : .outgoing
        let stripTitle = kind == .loan ? "Tiền vào" : "Tiền từ"

        return VStack(alignment: .leading, spacing: 6) {
            WalletNotesStrip(
                title: stripTitle,
                cards: walletCards,
                selectedCard: openingCard,
                preview: openingPreview(for: openingCard, direction: direction),
                onSelect: { choice in
                    focusedField = nil
                    openingCard = choice
                }
            )

            if openingCard != .none {
                Text(kind == .loan
                     ? "Sẽ ghi ngay giao dịch tiền vào thẻ ví đã chọn."
                     : "Sẽ ghi ngay giao dịch tiền ra từ thẻ ví đã chọn.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var noteGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Ghi chú (không bắt buộc)")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
            let displayed = note == initialNote ? amounts.note(note) : note
            TextField("Thêm ghi chú…", text: displayed == note ? $note : .constant(displayed),
                      prompt: CreditFormat.prompt("Thêm ghi chú…"), axis: .vertical)
                .disabled(displayed != note)
                .font(AppFont.body)
                .lineLimit(1...4)
                .focused($focusedField, equals: .note)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    LedgerColors.controlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
        }
    }

    @ViewBuilder
    private func amountInputRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        field: FormField
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                amountTextField(placeholder: placeholder, text: text, field: field, alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                amountTextField(placeholder: placeholder, text: text, field: field, alignment: .trailing)
                    .frame(maxWidth: 170)
            }
        }
        if let message = amountError(field) {
            Text(verbatim: message)
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.moneyOut)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func amountTextField(
        placeholder: String,
        text: Binding<String>,
        field: FormField,
        alignment: TextAlignment
    ) -> some View {
        let masked = amounts.hidden && focusedField != field
            && originalAmounts[field].map(LedgerFormat.plainAmount) == text.wrappedValue
        let displayed = Binding(get: { masked ? "" : text.wrappedValue }, set: { text.wrappedValue = $0 })
        let hint = masked ? LedgerFormat.maskedAmount : placeholder
        return TextField(hint, text: displayed, prompt: CreditFormat.prompt(hint))
            .keyboardType(.numberPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: field)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .accessibilityValue(masked ? LedgerFormat.maskedAmountSpoken : text.wrappedValue)
            .onChange(of: text.wrappedValue) { _, _ in
                errorMessage = nil
            }
            .onChange(of: focusedField) { oldValue, newValue in
                if newValue == field {
                    if let value = CreditFormat.parseAmount(text.wrappedValue, allowZero: true) {
                        text.wrappedValue = String(value)
                    }
                } else if oldValue == field {
                    if let value = CreditFormat.parseAmount(text.wrappedValue, allowZero: true) {
                        text.wrappedValue = LedgerFormat.plainAmount(value)
                    }
                }
            }
    }

    private var saveButton: some View {
        Button {
            handleSave()
        } label: {
            Text("Lưu")
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.onAccent)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(
                    canSave ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
        .disabled(!canSave)
        .confirmationDialog("Cập nhật các lần trả cũ?", isPresented: $confirmingRepayments, titleVisibility: .visible) {
            Button("Cập nhật") { handleSave(confirmedCount: repaymentCount) }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text(CreditFormat.repaymentMessage(repaymentCount))
        }
        .confirmationDialog(
            "Xác nhận lưu giao dịch",
            isPresented: $showingWarningsConfirm,
            titleVisibility: .visible
        ) {
            Button(CreditFormat.warningButton(pendingWarnings)) {
                handleSave(accepting: pendingWarnings)
            }
            Button("Hủy", role: .cancel) { pendingWarnings = [] }
        } message: {
            Text(CreditFormat.warningMessage(pendingWarnings, now: Date()))
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(LedgerColors.separator)
            .frame(height: 0.5)
    }

    // MARK: - Helpers & State

    private func nameLabel(for kind: CreditKind) -> String {
        switch kind {
        case .card: return "Tên thẻ hoặc ví trả sau"
        case .loan: return "Tên khoản vay"
        case .lent: return "Tên người vay"
        }
    }

    private func namePlaceholder(for kind: CreditKind) -> String {
        switch kind {
        case .card: return "Ví dụ: Thẻ Sao Mai"
        case .loan: return "Ví dụ: Vay mua xe"
        case .lent: return "Ví dụ: Minh"
        }
    }

    private func amountLabel(for kind: CreditKind) -> String {
        switch kind {
        case .card: return "Dư nợ hiện tại"
        case .loan: return "Số tiền còn nợ"
        case .lent: return "Số tiền còn phải thu"
        }
    }

    private func openingPreview(for choice: CardChoice, direction: Direction) -> WalletPreview? {
        guard let amount = parsedAmount, amount > 0 else { return nil }
        let draft = opening.creditEntry(direction: direction, amount: amount, card: choice, creditID: nil)
        return try? EntryStore.preview(draft, editing: nil, in: context)
    }

    private func selectNewKind(_ kind: CreditKind) {
        let apply = {
            chosenKind = kind
            guard kind != priorKind else { return }
            priorKind = kind
            errorMessage = nil
            limitText = ""
            installmentText = ""
            spendingCategoryID = nil
            openingCard = .none
            statementDay = 0
            paymentsAreSpending = false
            remindersOn = true
            dueDay = 15
            scheduleMode = kind == .lent ? .once : .monthly
            if kind == .lent {
                onceDate = LedgerFormat.calendar.date(byAdding: .day, value: 30, to: Date()) ?? Date()
            }
        }
        if reduceMotion {
            apply()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) {
                apply()
            }
        }
    }

    @MainActor
    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true
        defer { initialInputs = inputs }

        if let editingID {
            do {
                let draft = try CreditStore.draft(for: editingID, in: context)
                billDue = nil
                billText = ""
                originalAmounts[.bill] = nil
                errorMessage = nil
                chosenKind = draft.kind
                startedWithKind = true
                name = draft.name
                originalAmounts[.amount] = draft.amount
                originalAmounts[.limit] = draft.limit
                originalAmounts[.installment] = draft.installment
                if draft.kind == .card, draft.billed != nil {
                    let stored = try CreditStore.find(editingID, in: context)
                    let status = stored.status(now: Date())
                    if let start = status.statementKey, Credit.dayKey(stored.typedAt, calendar: LedgerFormat.calendar) >= start {
                        let remaining: Int64
                        if case .toPay(let due, _) = status.state { remaining = due } else { remaining = 0 }
                        originalAmounts[.bill] = remaining
                        billText = LedgerFormat.plainAmount(remaining)
                        billDue = status.due
                        billSchedule = draft.schedule
                        billUpdatedAt = stored.updatedAt
                    }
                }
                amountText = draft.amount.map(LedgerFormat.plainAmount) ?? ""
                limitText = draft.limit.map(LedgerFormat.plainAmount) ?? ""
                installmentText = draft.installment.map(LedgerFormat.plainAmount) ?? ""
                switch draft.schedule {
                case .none:
                    scheduleMode = .none
                case .once(let date):
                    scheduleMode = .once
                    onceDate = date
                case .monthly(let day, let stmt):
                    scheduleMode = .monthly
                    dueDay = day
                    statementDay = stmt ?? 0
                }
                paymentsAreSpending = draft.paymentsAreSpending
                spendingCategoryID = draft.spendingCategoryID
                remindersOn = draft.remindersOn
                daysBefore = draft.daysBefore
                reminderHour = draft.hour
                reminderMinute = draft.minute
                initialNote = draft.note
                note = draft.note
            } catch {
                errorMessage = error.localizedDescription
            }
        } else if let initialKind {
            startedWithKind = true
            selectNewKind(initialKind)
        }
    }

    @MainActor
    private func handleSave(accepting: [EntryWarning] = [], confirmedCount: Int? = nil) {
        guard canSave, let kind = chosenKind, let amount = parsedAmount else { return }
        focusedField = nil

        var draft = CreditDraft(kind: kind)
        draft.opening = opening
        draft.name = trimmedName
        draft.amount = amount
        draft.originalAmount = originalAmounts[.amount]
        draft.schedule = effectiveSchedule
        draft.limit = kind == .card ? parsedLimit : nil
        draft.installment = (kind != .card && scheduleMode == .monthly) ? parsedInstallment : nil
        draft.paymentsAreSpending = kind == .loan ? paymentsAreSpending : false
        draft.spendingCategoryID = (kind == .loan && paymentsAreSpending) ? spendingCategoryID : nil
        draft.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.remindersOn = effectiveSchedule != .none && remindersOn
        draft.daysBefore = daysBefore
        draft.hour = reminderHour
        draft.minute = reminderMinute
        draft.openingCard = (!isEditing && (kind == .loan || kind == .lent)) ? openingCard : .none

        do {
            if let entry = draft.openingEntry {
                let warnings = try EntryStore.warnings(for: entry, editing: nil, in: context)
                if !warnings.allSatisfy({ accepting.contains($0) }) {
                    pendingWarnings = warnings
                    Task { @MainActor in showingWarningsConfirm = true }
                    return
                }
            }
            if let count = try draft.changedRepayments(editing: editingID, in: context), count != confirmedCount {
                repaymentCount = count
                confirmingRepayments = true
                return
            }
            var correctedDue: Date?
            if let editingID {
                let stored = try CreditStore.find(editingID, in: context)
                let now = Date()
                let bill = showsBill ? CreditFormat.parseAmount(billText) : nil
                let billChanged = showsBill && bill != originalAmounts[.bill]
                let status = stored.status(now: now)
                if status.conflictsWithCorrection(from: draft.originalAmount, to: amount, billChanged: billChanged) {
                    needsReload = true
                    return
                }
                if showsBill, let due = billDue, billChanged || amount != draft.originalAmount {
                    guard stored.updatedAt == billUpdatedAt,
                          Credit.isCurrentDue(due, schedule: draft.schedule, now: now, calendar: LedgerFormat.calendar) else {
                        needsReload = true
                        return
                    }
                    if billChanged {
                        draft.billed = bill
                        correctedDue = due
                    }
                }
            }
            try CreditStore.save(draft, editing: editingID, screenDue: correctedDue, accepting: accepting, in: context)
            onSaved(kind)
            if draft.remindersOn {
                Task { await Reminders.shared.requestPermissionIfNeeded() }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension CreditDraft {
    @MainActor
    func changedRepayments(editing id: PersistentIdentifier?, in context: ModelContext) throws -> Int? {
        guard kind == .loan, let id else { return nil }
        let loan = try CreditStore.find(id, in: context)
        guard loan.paymentsAreSpending != paymentsAreSpending || loan.spendingCategoryID != spendingCategoryID else {
            return nil
        }
        let payments = (loan.entries ?? []).compactMap(\.postingRow).filter { $0.direction == .outgoing }
        guard !payments.isEmpty else { return nil }
        let transfer: Transfer? = paymentsAreSpending ? nil : .payDebt
        return payments.filter {
            !$0.possibleDuplicate && ($0.transfer != transfer || $0.categoryID != spendingCategoryID)
        }.count
    }
}
