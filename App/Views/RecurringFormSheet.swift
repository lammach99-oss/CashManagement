import CashCore
import SwiftData
import SwiftUI

struct RecurringFormSheet: View {
    @ScaledMetric(relativeTo: .body) private var categoryIconSize: CGFloat = 22
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let editing: RecurringSnapshot?

    @State private var direction: Direction = .outgoing
    @State private var amountText = ""
    @State private var amounts = SheetAmounts()
    @State private var content = ""
    @State private var categoryID: String?
    @State private var card: CardChoice = .none
    @State private var day = 1
    @State private var everyMonths = 1
    @State private var initialEveryMonths = 1
    @State private var startDate = Date()
    @State private var hasEndDate = false
    @State private var endDate = Date()

    @State private var categories: [SpendingCategory] = []
    @State private var cards: [AssetSnapshot] = []
    @State private var creditCards: [CreditSnapshot] = []
    @State private var showingCategoryPicker = false
    @State private var errorMessage: String?
    @State private var didLoad = false
    @State private var isSaving = false

    @State private var initialDirection: Direction = .outgoing
    @State private var initialAmountText = ""
    @State private var initialContent = ""
    @State private var initialCategoryID: String?
    @State private var initialCard: CardChoice = .none
    @State private var initialDay = 1
    @State private var initialStartDate = Date()
    @State private var initialHasEndDate = false
    @State private var initialEndDate = Date()

    @FocusState private var focusedField: FormField?

    init(editing: RecurringSnapshot? = nil) {
        self.editing = editing
    }

    private enum FormField: Hashable {
        case amount
        case content
    }

    private var navigationTitle: String {
        editing == nil ? "Thêm khoản lặp lại" : "Sửa khoản lặp lại"
    }

    private var trimmedAmountText: String {
        amountText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var parsedAmount: Int64? {
        guard !trimmedAmountText.isEmpty else { return nil }
        return CreditFormat.parseAmount(trimmedAmountText, allowZero: false)
    }

    private var amountValidationError: String? {
        guard !trimmedAmountText.isEmpty, parsedAmount == nil else { return nil }
        return "Hãy nhập số tiền từ 1 đến \(LedgerFormat.unsignedAmount(Portfolio.maximumAmount))."
    }

    private var endDateValidationError: String? {
        guard hasEndDate else { return nil }
        let calendar = LedgerFormat.calendar
        if Credit.dayKey(endDate, calendar: calendar) < Credit.dayKey(startDate, calendar: calendar) {
            return "Ngày kết thúc không được trước ngày bắt đầu."
        }
        return nil
    }

    private var canSave: Bool {
        didLoad && !isSaving && amountValidationError == nil && endDateValidationError == nil
    }

    private var hasUnsavedChanges: Bool {
        guard didLoad else { return false }
        let calendar = LedgerFormat.calendar
        let startChanged = Credit.dayKey(startDate, calendar: calendar) != Credit.dayKey(initialStartDate, calendar: calendar)
        let endChanged = hasEndDate != initialHasEndDate
            || (hasEndDate && Credit.dayKey(endDate, calendar: calendar) != Credit.dayKey(initialEndDate, calendar: calendar))
        return direction != initialDirection
            || amountText != initialAmountText
            || content != initialContent
            || categoryID != initialCategoryID
            || card != initialCard
            || day != initialDay
            || everyMonths != initialEveryMonths
            || startChanged
            || endChanged
    }

    private var intervalOptions: [Int] {
        var values: Set<Int> = [1, 2, 3, 6, 12]
        if initialEveryMonths > 0 { values.insert(initialEveryMonths) }
        if everyMonths > 0 { values.insert(everyMonths) }
        return values.sorted()
    }

    private var selectedCategory: SpendingCategory? {
        guard let categoryID else { return nil }
        return categories.first { $0.id == categoryID }
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private var directionBinding: Binding<Direction> {
        Binding(
            get: { direction },
            set: { newDirection in
                switchDirection(to: newDirection)
            }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Picker("Loại giao dịch", selection: directionBinding) {
                            Text("Chi").tag(Direction.outgoing)
                            Text("Thu").tag(Direction.incoming)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        entryFieldsGroup

                        hairline

                        scheduleGroup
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
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { amounts.button }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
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
                    direction: direction,
                    selectedID: categoryID
                ) { pickedID in
                    categoryID = pickedID
                }
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onLedgerRefresh {
            if didLoad { reloadChoices() } else { loadInitialState() }
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .environment(amounts)
        .holdsSync()
        .presentationDetents([.large])
    }

    private var entryFieldsGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                amountRow

                Text("Để trống nếu mỗi tháng một khác.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if let amountValidationError {
                    validationLine(amountValidationError)
                }
            }

            hairline

            VStack(alignment: .leading, spacing: 6) {
                Text("Nội dung")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)

                let displayed = content == initialContent ? amounts.note(content) : content
                TextField("Ví dụ: Tiền nhà, Tiền điện…", text: displayed == content ? $content : .constant(displayed),
                          axis: .vertical)
                    .disabled(displayed != content)
                    .font(AppFont.body)
                    .lineLimit(1...3)
                    .focused($focusedField, equals: .content)
                    .submitLabel(.done)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LedgerColors.controlFill,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .onSubmit {
                        focusedField = nil
                    }
            }

            hairline

            categoryRow

            hairline

            WalletNotesStrip(
                title: direction == .outgoing ? "Trả bằng" : "Nhận vào",
                cards: cards,
                creditCards: direction == .outgoing ? creditCards : [],
                selectedCard: card,
                preview: nil,
                onSelect: { choice in
                    focusedField = nil
                    card = choice
                }
            )
        }
    }

    @ViewBuilder
    private var amountRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text("Số tiền")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                amountField(alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Số tiền")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                amountField(alignment: .trailing)
                    .frame(maxWidth: 180)
            }
        }
    }

    private func amountField(alignment: TextAlignment) -> some View {
        let masked = amounts.hidden && focusedField != .amount
            && editing?.draft.entry.amount != nil && parsedAmount == editing?.draft.entry.amount
        let displayed = Binding(get: { masked ? "" : amountText }, set: { amountText = $0 })
        return TextField(masked ? LedgerFormat.maskedAmount : "Nhập khi ghi", text: displayed)
            .keyboardType(.numberPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: .amount)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .accessibilityLabel("Số tiền")
            .accessibilityValue(masked ? LedgerFormat.maskedAmountSpoken : amountText)
            .onChange(of: focusedField) { oldValue, newValue in
                if newValue == .amount {
                    if let value = CreditFormat.parseAmount(amountText, allowZero: false) {
                        amountText = String(value)
                    }
                } else if oldValue == .amount {
                    if let value = CreditFormat.parseAmount(amountText, allowZero: false) {
                        amountText = LedgerFormat.plainAmount(value)
                    }
                }
            }
    }

    private var categoryRow: some View {
        let categoryName = selectedCategory?.name ?? "Chưa phân loại"
        return Button {
            focusedField = nil
            showingCategoryPicker = true
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Danh mục")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        HStack(spacing: 6) {
                            CategoryIcon(
                                categoryID: selectedCategory?.id,
                                symbol: selectedCategory?.symbol,
                                caption: categoryName,
                                placement: .beside,
                                size: categoryIconSize,
                                captionFont: AppFont.body,
                                captionColor: selectedCategory == nil ? LedgerColors.secondaryText : .primary
                            )
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .symbolVariant(.none)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    HStack(spacing: 10) {
                        Text("Danh mục")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        CategoryIcon(
                            categoryID: selectedCategory?.id,
                            symbol: selectedCategory?.symbol,
                            caption: categoryName,
                            placement: .beside,
                            size: categoryIconSize,
                            captionFont: AppFont.body,
                            captionColor: selectedCategory == nil ? LedgerColors.secondaryText : .primary
                        )
                        Image(systemName: "chevron.right")
                            .symbolVariant(.none)
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Danh mục, \(categoryName)")
        .accessibilityHint("Chạm để chọn hoặc bỏ danh mục")
    }

    private var scheduleGroup: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                dayPickerRow

                Text("Tháng ít ngày hơn sẽ dùng ngày cuối tháng.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            hairline

            intervalPickerRow

            hairline

            datePickerRow(title: "Ngày bắt đầu", selection: $startDate)

            hairline

            Toggle(isOn: $hasEndDate) {
                Text("Có ngày kết thúc")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
            }
            .tint(LedgerColors.switchOn)
            .frame(minHeight: 44)
            .onChange(of: hasEndDate) { _, enabled in
                if enabled {
                    let calendar = LedgerFormat.calendar
                    if Credit.dayKey(endDate, calendar: calendar) < Credit.dayKey(startDate, calendar: calendar) {
                        endDate = startDate
                    }
                }
            }

            if hasEndDate {
                hairline

                VStack(alignment: .leading, spacing: 6) {
                    datePickerRow(title: "Ngày kết thúc", selection: $endDate)

                    if let endDateValidationError {
                        validationLine(endDateValidationError)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var dayPickerRow: some View {
        let picker = Picker("Ngày trong tháng", selection: $day) {
            ForEach(1...31, id: \.self) { value in
                Text(verbatim: "Ngày \(value)").tag(value)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text("Ngày trong tháng")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                picker
                    .frame(minHeight: 44, alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Ngày trong tháng")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                picker
                    .frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder
    private var intervalPickerRow: some View {
        let picker = Picker("Lặp lại", selection: $everyMonths) {
            ForEach(intervalOptions, id: \.self) { months in
                Text(verbatim: intervalTitle(months)).tag(months)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text("Lặp lại")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                picker
                    .frame(minHeight: 44, alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Lặp lại")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                picker
                    .frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder
    private func datePickerRow(title: String, selection: Binding<Date>) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                DatePicker(title, selection: selection, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .labelsHidden()
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        } else {
            HStack(spacing: 12) {
                Text(verbatim: title)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                DatePicker(title, selection: selection, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .labelsHidden()
            }
            .frame(minHeight: 44)
        }
    }

    private func validationLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .symbolVariant(.none)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(AppFont.label)
        .foregroundStyle(LedgerColors.moneyOut)
        .accessibilityElement(children: .combine)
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
    }

    private var hairline: some View {
        Rectangle()
            .fill(LedgerColors.separator)
            .frame(height: 0.5)
    }

    private func intervalTitle(_ months: Int) -> String {
        months == 1 ? "Mỗi tháng" : "Mỗi \(months) tháng"
    }

    @MainActor
    private func loadInitialState() {
        didLoad = true
        if let editing {
            let draft = editing.draft
            direction = draft.entry.direction
            amountText = draft.entry.amount.map(LedgerFormat.plainAmount) ?? ""
            content = draft.entry.content
            categoryID = draft.entry.categoryID
            card = draft.entry.card
            day = draft.day
            everyMonths = draft.everyMonths
            initialEveryMonths = draft.everyMonths
            startDate = draft.start
            hasEndDate = draft.end != nil
            endDate = draft.end ?? draft.start
        } else {
            let defaultDraft = (try? EntryStore.newDraft(in: context)) ?? EntryDraft()
            direction = .outgoing
            amountText = ""
            content = ""
            categoryID = nil
            card = defaultDraft.card
            day = 1
            everyMonths = 1
            initialEveryMonths = 1
            startDate = Date()
            hasEndDate = false
            endDate = startDate
        }

        reloadChoices()

        initialDirection = direction
        initialAmountText = amountText
        initialContent = content
        initialCategoryID = categoryID
        initialCard = card
        initialDay = day
        initialStartDate = startDate
        initialHasEndDate = hasEndDate
        initialEndDate = endDate
    }

    @MainActor
    private func reloadChoices() {
        do {
            categories = try EntryStore.categories(direction, in: context)
            cards = try EntryStore.cards(in: context)
            creditCards = try EntryStore.creditCards(in: context)
            if let existing = categoryID, !categories.contains(where: { $0.id == existing }) {
                categoryID = nil
            }
            switch card {
            case .asset(let id):
                if !cards.contains(where: { $0.id == id }) {
                    card = .none
                }
            case .credit(let id):
                if direction != .outgoing || !creditCards.contains(where: { $0.id == id }) {
                    card = .none
                }
            case .none:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func switchDirection(to newDirection: Direction) {
        guard direction != newDirection else { return }
        focusedField = nil
        direction = newDirection
        if newDirection != .outgoing, case .credit = card {
            card = .none
        }
        do {
            let loaded = try EntryStore.categories(newDirection, in: context)
            categories = loaded
            if let existing = categoryID, !loaded.contains(where: { $0.id == existing }) {
                categoryID = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleSave() {
        guard canSave else { return }
        isSaving = true
        focusedField = nil
        let entry = EntryDraft(
            direction: direction,
            amount: parsedAmount,
            categoryID: categoryID,
            content: content.trimmingCharacters(in: .whitespacesAndNewlines),
            date: startDate,
            card: card
        )
        let draft = RecurringDraft(
            entry: entry,
            day: day,
            everyMonths: everyMonths,
            start: startDate,
            end: hasEndDate ? endDate : nil
        )
        do {
            try RecurringStore.save(draft, editing: editing?.id, in: context)
            dismiss()
        } catch {
            isSaving = false
            errorMessage = error.localizedDescription
        }
    }
}
