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

    @State private var chosenKind: CreditKind?
    @State private var startedWithKind = false

    @State private var name = ""
    @State private var amountText = ""
    @State private var originalAmounts: [FormField: Int64] = [:]
    @State private var pendingWarnings: [EntryWarning] = []
    @State private var showingWarningsConfirm = false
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

    @State private var note = ""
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

    private var hasInvalidLimit: Bool {
        let trimmed = limitText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && parsedLimit == nil
    }

    private var parsedInstallment: Int64? {
        let trimmed = installmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return CreditFormat.parseAmount(trimmed, allowZero: false)
    }

    private var hasInvalidInstallment: Bool {
        let trimmed = installmentText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && parsedInstallment == nil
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
        guard !hasInvalidLimit, !hasInvalidInstallment else { return false }
        return true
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
                    .foregroundStyle(.tertiary)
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

                TextField(namePlaceholder(for: kind), text: $name)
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
            TextField("Thêm ghi chú…", text: $note, axis: .vertical)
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
    }

    private func amountTextField(
        placeholder: String,
        text: Binding<String>,
        field: FormField,
        alignment: TextAlignment
    ) -> some View {
        let masked = LedgerFormat.hidesAmounts && focusedField != field
            && originalAmounts[field].map(LedgerFormat.plainAmount) == text.wrappedValue
        let displayed = Binding(get: { masked ? "" : text.wrappedValue }, set: { text.wrappedValue = $0 })
        return TextField(masked ? LedgerFormat.maskedAmount : placeholder, text: displayed)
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
                .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50)
                .background(
                    canSave ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
        .disabled(!canSave)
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
            errorMessage = nil
            switch kind {
            case .card:
                scheduleMode = .monthly
                dueDay = 15
                statementDay = 0
                remindersOn = true
                paymentsAreSpending = false
            case .loan:
                scheduleMode = .monthly
                dueDay = 15
                remindersOn = true
                paymentsAreSpending = false
            case .lent:
                scheduleMode = .once
                onceDate = LedgerFormat.calendar.date(byAdding: .day, value: 30, to: Date()) ?? Date()
                remindersOn = true
                paymentsAreSpending = false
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

        if let editingID {
            do {
                let draft = try CreditStore.draft(for: editingID, in: context)
                chosenKind = draft.kind
                startedWithKind = true
                name = draft.name
                originalAmounts[.amount] = draft.amount
                originalAmounts[.limit] = draft.limit
                originalAmounts[.installment] = draft.installment
                if let amount = draft.amount {
                    amountText = LedgerFormat.plainAmount(amount)
                }
                if let limit = draft.limit {
                    limitText = LedgerFormat.plainAmount(limit)
                }
                if let installment = draft.installment {
                    installmentText = LedgerFormat.plainAmount(installment)
                }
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
    private func handleSave(accepting: [EntryWarning] = []) {
        guard let kind = chosenKind, let amount = parsedAmount else { return }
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
            try CreditStore.save(draft, editing: editingID, accepting: accepting, in: context)
            if draft.remindersOn {
                Task { await Reminders.shared.requestPermissionIfNeeded() }
            }
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
