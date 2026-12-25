import CashCore
import SwiftData
import SwiftUI

struct RecordOccurrenceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let occurrence: RecurringOccurrence

    @State private var expression = AmountExpression()
    @State private var content = ""
    @State private var categoryID: String?
    @State private var card: CardChoice = .none
    @State private var date = Date()
    @State private var maxDate = Date()
    @State private var categories: [SpendingCategory] = []
    @State private var cards: [AssetSnapshot] = []
    @State private var creditCards: [CreditSnapshot] = []
    @State private var showingCategoryPicker = false
    @State private var pendingWarnings: [EntryWarning] = []
    @State private var showingWarningsConfirm = false
    @State private var errorMessage: String?
    @State private var didLoad = false
    @State private var initialAmount: Int64?
    @State private var initialContent = ""
    @State private var initialCategoryID: String?
    @State private var initialCard: CardChoice = .none
    @State private var initialDate = Date()
    @FocusState private var isContentFocused: Bool

    private var direction: Direction {
        occurrence.entry.direction
    }

    private var selectedCategory: SpendingCategory? {
        guard let categoryID else { return nil }
        return categories.first { $0.id == categoryID }
    }

    private var canSave: Bool {
        didLoad && expression.problem == nil && (expression.value ?? 0) > 0
    }

    private var hasUnsavedChanges: Bool {
        guard didLoad else { return false }
        return expression.value != initialAmount
            || expression.isCalculation
            || content != initialContent
            || categoryID != initialCategoryID
            || card != initialCard
            || date != initialDate
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        OccurrenceAmountHeader(
                            direction: direction,
                            expression: expression
                        ) {
                            isContentFocused = false
                        }
                        .padding(.vertical, 14)

                        contentInputRow

                        hairline

                        categoryRow
                            .padding(.vertical, 2)

                        hairline

                        WalletNotesStrip(
                            title: direction == .outgoing ? "Trả bằng" : "Nhận vào",
                            cards: cards,
                            creditCards: direction == .outgoing ? creditCards : [],
                            selectedCard: card,
                            preview: cardPreview,
                            onSelect: { choice in
                                isContentFocused = false
                                card = choice
                            }
                        )
                        .padding(.vertical, 2)

                        hairline

                        dateRow
                            .padding(.vertical, 2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)

                VStack(spacing: 10) {
                    if !isContentFocused {
                        CalculatorKeypad(
                            keyHeight: dynamicTypeSize.isAccessibilitySize ? 52 : 44,
                            operationsEnabled: expression.canAppendOperation,
                            onKey: { key in expression.append(key) },
                            onOperation: { op in expression.append(op) },
                            onDelete: { expression.deleteLast() },
                            onClear: { expression.clear() }
                        )
                    }

                    saveButton
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 12)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle("Ghi khoản lặp lại")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Xong") {
                        isContentFocused = false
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
            .confirmationDialog(
                "Xác nhận lưu giao dịch",
                isPresented: $showingWarningsConfirm,
                titleVisibility: .visible
            ) {
                Button(CreditFormat.warningButton(pendingWarnings)) {
                    commitSave(accepting: pendingWarnings)
                }
                Button("Hủy", role: .cancel) {
                    pendingWarnings = []
                }
            } message: {
                Text(CreditFormat.warningMessage(pendingWarnings, now: maxDate))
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
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private var hairline: some View {
        Rectangle()
            .fill(LedgerColors.separator)
            .frame(height: 0.5)
    }

    private var contentInputRow: some View {
        HStack(spacing: 8) {
            TextField("Nội dung", text: $content, axis: .vertical)
                .font(AppFont.body)
                .lineLimit(1...3)
                .focused($isContentFocused)
                .submitLabel(.done)
                .onSubmit {
                    isContentFocused = false
                }

            if !content.isEmpty {
                Button {
                    content = ""
                } label: {
                    Image(systemName: "xmark.circle")
                        .symbolVariant(.none)
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -8)
                .padding(.trailing, -10)
                .accessibilityLabel("Xóa nội dung")
            }
        }
        .frame(minHeight: 44)
    }

    private var categoryRow: some View {
        let categoryName = selectedCategory?.name ?? "Chưa phân loại"
        return Button {
            isContentFocused = false
            showingCategoryPicker = true
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Danh mục")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                        HStack(spacing: 6) {
                            CategoryIcon(
                                categoryID: selectedCategory?.id,
                                symbol: selectedCategory?.symbol,
                                caption: categoryName,
                                placement: .beside,
                                size: 22,
                                captionFont: AppFont.rowTitle,
                                captionColor: selectedCategory == nil ? LedgerColors.secondaryText : .primary
                            )
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .symbolVariant(.none)
                                .font(AppFont.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 4)
                } else {
                    HStack(spacing: 8) {
                        Text("Danh mục")
                            .font(AppFont.body)
                            .foregroundStyle(LedgerColors.secondaryText)
                        Spacer(minLength: 8)
                        CategoryIcon(
                            categoryID: selectedCategory?.id,
                            symbol: selectedCategory?.symbol,
                            caption: categoryName,
                            placement: .beside,
                            size: 22,
                            captionFont: AppFont.rowTitle,
                            captionColor: selectedCategory == nil ? LedgerColors.secondaryText : .primary
                        )
                        Image(systemName: "chevron.right")
                            .symbolVariant(.none)
                            .font(AppFont.caption)
                            .foregroundStyle(.tertiary)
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

    private var dateRow: some View {
        let upperBound = max(maxDate, date)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ngày")
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                    DatePicker(
                        "Ngày",
                        selection: $date,
                        in: ...upperBound,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 8) {
                    Text("Ngày")
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                    Spacer(minLength: 8)
                    DatePicker(
                        "Ngày",
                        selection: $date,
                        in: ...upperBound,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var saveButton: some View {
        Button {
            handleSaveTapped()
        } label: {
            Text("Ghi")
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

    private var cardPreview: WalletPreview? {
        guard expression.problem == nil, let amount = expression.value, amount > 0 else { return nil }
        let draft = EntryDraft(
            direction: direction,
            amount: amount,
            categoryID: categoryID,
            content: content,
            date: min(date, maxDate),
            card: card
        )
        return try? EntryStore.preview(draft, editing: nil, in: context)
    }

    @MainActor
    private func loadInitialState() {
        didLoad = true
        maxDate = Date()

        let entry = occurrence.entry
        content = entry.content
        categoryID = entry.categoryID
        date = min(entry.date, maxDate)
        card = entry.card

        if let amount = entry.amount, amount > 0, amount <= Portfolio.maximumAmount {
            expression = AmountExpression(amount)
            initialAmount = amount
        } else {
            expression = AmountExpression()
            initialAmount = nil
        }

        reloadChoices()

        initialContent = content
        initialCategoryID = categoryID
        initialCard = card
        initialDate = date
    }

    @MainActor
    private func reloadChoices() {
        maxDate = Date()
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
    private func handleSaveTapped() {
        guard expression.problem == nil, let amount = expression.value, amount > 0 else { return }
        isContentFocused = false
        let now = Date()
        maxDate = now
        if date > now {
            date = now
        }
        commitSave(accepting: [])
    }

    @MainActor
    private func commitSave(accepting: [EntryWarning]) {
        guard expression.problem == nil, let amount = expression.value, amount > 0 else { return }
        let draft = EntryDraft(
            direction: direction,
            amount: amount,
            categoryID: categoryID,
            content: content,
            date: min(date, maxDate),
            card: card
        )
        do {
            try RecurringStore.record(occurrence.id, entry: draft, accepting: accepting, in: context)
            dismiss()
        } catch EntryError.confirm {
            do {
                pendingWarnings = try EntryStore.warnings(for: draft, editing: nil, in: context)
                // Let the previous confirmation dismiss before presenting a changed warning.
                Task { @MainActor in showingWarningsConfirm = true }
            } catch {
                errorMessage = error.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct OccurrenceAmountHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let direction: Direction
    let expression: AmountExpression
    let onTap: () -> Void

    private var problemMessage: String? {
        guard let problem = expression.problem else { return nil }
        switch problem {
        case .divisionByZero: return "Không chia được cho 0"
        case .negative: return "Kết quả nhỏ hơn 0"
        case .tooLarge: return "Số quá lớn"
        }
    }

    private var displayValue: String {
        if expression.problem != nil {
            return "\u{2013}"
        }
        if let value = expression.value, value > 0 {
            return LedgerFormat.unsignedAmount(value)
        }
        return LedgerFormat.unsignedAmount(0)
    }

    private var heroColor: Color {
        if expression.problem != nil {
            return LedgerColors.secondaryText
        }
        if let value = expression.value, value > 0 {
            return direction == .outgoing ? LedgerColors.moneyOut : .primary
        }
        return LedgerColors.secondaryText.opacity(0.6)
    }

    private var accessibilityValueText: String {
        guard expression.isCalculation else {
            return problemMessage ?? displayValue
        }
        let operatorWords: [String: String] = [
            AmountExpression.Operation.add.symbol: "cộng",
            AmountExpression.Operation.subtract.symbol: "trừ",
            AmountExpression.Operation.multiply.symbol: "nhân",
            AmountExpression.Operation.divide.symbol: "chia"
        ]
        let tokens = expression.text(LedgerFormat.plainAmount)
            .split(separator: " ")
            .map(String.init)
        let hasPendingOperation = tokens.last.map { operatorWords[$0] != nil } ?? false
        let spokenExpression = tokens.map { operatorWords[$0] ?? $0 }.joined(separator: " ")

        var parts = [spokenExpression, problemMessage ?? displayValue]
        if hasPendingOperation {
            parts.append("đang chờ số tiếp theo")
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                if let problemMessage {
                    Text(verbatim: problemMessage)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.moneyOut)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                } else if expression.isCalculation {
                    Text(verbatim: expression.text(LedgerFormat.plainAmount))
                        .font(AppFont.label)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.expressionText)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.head)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                }

                AmountText(value: displayValue, smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(heroColor)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: displayValue)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Số tiền \(direction == .incoming ? "thu" : "chi")")
        .accessibilityValue(accessibilityValueText)
        .accessibilityHint("Chạm để hiện bàn phím số")
    }
}
