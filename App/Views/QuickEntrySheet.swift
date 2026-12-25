import CashCore
import SwiftData
import SwiftUI

struct QuickEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let target: QuickEntryTarget
    let onSaved: (@MainActor () -> Void)?

    @State private var draft: EntryDraft? = nil
    @State private var expression = AmountExpression()
    @State private var categories: [SpendingCategory] = []
    @State private var cards: [AssetSnapshot] = []
    @State private var creditCards: [CreditSnapshot] = []
    @State private var keptCardName: String? = nil
    @State private var maxDate = Date()
    @State private var showRawNotice = false
    @State private var showingAddCategoryAlert = false
    @State private var newCategoryName = ""
    @State private var pendingCategoryDeletion: SpendingCategory? = nil
    @State private var pendingWarnings: [EntryWarning] = []
    @State private var showingWarningsConfirm = false
    @State private var errorMessage: String? = nil
    @State private var didLoad = false
    @State private var editSaveFeedbackCount = 0
    @FocusState private var isContentFocused: Bool

    init(
        target: QuickEntryTarget,
        onSaved: (@MainActor () -> Void)? = nil
    ) {
        self.target = target
        self.onSaved = onSaved
    }

    private static let builtInIDs = Set(Categories.builtIn.map(\.id))

    private var navigationTitle: String {
        switch target.mode {
        case .new:
            return "Nhập giao dịch"
        case .edit:
            return "Sửa giao dịch"
        case .review:
            return "Bổ sung giao dịch"
        #if DEBUG
        case .demoNew, .demoCalc:
            return "Nhập giao dịch"
        #endif
        }
    }

    private var editingID: PersistentIdentifier? {
        switch target.mode {
        case .new:
            return nil
        case .edit(let id):
            return id
        case .review(let snapshot):
            return snapshot.id
        #if DEBUG
        case .demoNew, .demoCalc:
            return nil
        #endif
        }
    }

    private var reviewSnapshot: NoticeSnapshot? {
        if case .review(let snapshot) = target.mode {
            return snapshot
        }
        return nil
    }

    private var canSave: Bool {
        guard draft != nil, expression.problem == nil, let amount = expression.value else { return false }
        return amount > 0
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private var hasCategoryDeletion: Binding<Bool> {
        Binding(
            get: { pendingCategoryDeletion != nil },
            set: { if !$0 { pendingCategoryDeletion = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let currentDraft = draft {
                    let directionBinding = Binding<Direction>(
                        get: { currentDraft.direction },
                        set: { newDirection in
                            switchDirection(to: newDirection)
                        }
                    )

                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Picker("Loại giao dịch", selection: directionBinding) {
                                Text("Chi").tag(Direction.outgoing)
                                Text("Thu").tag(Direction.incoming)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .padding(.top, 4)

                            QuickEntryAmountHeader(
                                direction: currentDraft.direction,
                                expression: expression
                            ) {
                                isContentFocused = false
                            }
                            .padding(.vertical, 12)

                            contentInputRow

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

                            if let reviewSnapshot {
                                CollapsibleRawNoticeRow(
                                    snapshot: reviewSnapshot,
                                    isExpanded: $showRawNotice
                                )

                                Rectangle()
                                    .fill(LedgerColors.separator)
                                    .frame(height: 0.5)
                            }

                            QuickEntryCategoryGrid(
                                categories: categories,
                                selectedID: currentDraft.categoryID,
                                builtInIDs: Self.builtInIDs,
                                onSelect: { categoryID in
                                    isContentFocused = false
                                    draft?.categoryID = categoryID
                                },
                                onAdd: {
                                    isContentFocused = false
                                    newCategoryName = ""
                                    showingAddCategoryAlert = true
                                },
                                onRequestDelete: { category in
                                    pendingCategoryDeletion = category
                                }
                            )
                            .padding(.vertical, 12)

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

                            WalletNotesStrip(
                                title: currentDraft.direction == .outgoing ? "Trả bằng" : "Nhận vào",
                                cards: cards,
                                creditCards: creditCards,
                                selectedCard: currentDraft.card,
                                unavailableCardName: keptCardName,
                                preview: cardPreview(currentDraft),
                                onSelect: { choice in
                                    isContentFocused = false
                                    draft?.card = choice
                                    keptCardName = resolveKeptCardName(for: choice, among: cards)
                                }
                            )
                            .padding(.vertical, 2)

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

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
                } else {
                    Spacer()
                }
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(navigationTitle)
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
            .alert("Thêm danh mục", isPresented: $showingAddCategoryAlert) {
                TextField("Tên danh mục", text: $newCategoryName)
                Button("Thêm") {
                    addCustomCategory()
                }
                Button("Hủy", role: .cancel) {}
            }
            .confirmationDialog(
                "Xóa danh mục này?",
                isPresented: hasCategoryDeletion,
                titleVisibility: .visible,
                presenting: pendingCategoryDeletion
            ) { category in
                Button("Xóa danh mục", role: .destructive) {
                    deleteCustomCategory(category)
                }
                Button("Hủy", role: .cancel) {}
            } message: { category in
                Text("Các giao dịch thuộc \u{201C}\(category.name)\u{201D} sẽ chuyển về Chưa phân loại.")
            }
            .confirmationDialog(
                "Xác nhận lưu giao dịch",
                isPresented: $showingWarningsConfirm,
                titleVisibility: .visible
            ) {
                Button(confirmWarningButtonTitle) {
                    commitSave(accepting: pendingWarnings)
                }
                Button("Hủy", role: .cancel) {
                    pendingWarnings = []
                }
            } message: {
                Text(warningMessage)
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .sensoryFeedback(.success, trigger: editSaveFeedbackCount)
        .onAppear {
            loadInitialState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in reloadCards() }
        .onReceive(NotificationCenter.default.publisher(for: AssetStore.didChange)) { _ in reloadCards() }
        .onReceive(NotificationCenter.default.publisher(for: CreditStore.didChange)) { _ in reloadCards() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in reloadCards() }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private var contentBinding: Binding<String> {
        Binding(
            get: { draft?.content ?? "" },
            set: { draft?.content = $0 }
        )
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: { draft?.date ?? maxDate },
            set: { draft?.date = $0 }
        )
    }

    private var contentInputRow: some View {
        HStack(spacing: 8) {
            TextField("Nội dung", text: contentBinding, axis: .vertical)
                .font(AppFont.body)
                .lineLimit(1...3)
                .focused($isContentFocused)
                .submitLabel(.done)
                .onSubmit {
                    isContentFocused = false
                }

            if !(draft?.content.isEmpty ?? true) {
                Button {
                    draft?.content = ""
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

    private var dateRow: some View {
        let upperBound = max(maxDate, draft?.date ?? maxDate)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ngày")
                        .font(AppFont.body)
                        .foregroundStyle(LedgerColors.secondaryText)
                    DatePicker(
                        "Ngày",
                        selection: dateBinding,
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
                        selection: dateBinding,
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

    private var confirmWarningButtonTitle: String {
        if pendingWarnings.count == 1, case .notEnough = pendingWarnings[0] {
            return "Lưu và đưa thẻ về 0\u{00A0}₫"
        }
        return "Vẫn lưu"
    }

    private var warningMessage: String {
        let calendar = LedgerFormat.calendar
        return pendingWarnings.map { warning in
            switch warning {
            case .possibleDuplicate(let notice):
                let timeText = LedgerFormat.lastSyncDateTime(
                    notice.receivedAt,
                    now: maxDate,
                    calendar: calendar
                )
                let summary = "\(notice.rowTitle) (\(notice.sourceName), \(timeText))"
                return "Có giao dịch giống vậy: \(summary). Vẫn lưu?"
            case .notEnough(let card, let balance):
                return "Thẻ \(card) chỉ còn \(LedgerFormat.displayAmount(balance)). Lưu và đưa thẻ về 0\u{00A0}₫?"
            }
        }.joined(separator: "\n")
    }

    private func cardPreview(_ draft: EntryDraft) -> WalletPreview? {
        guard expression.problem == nil, let amount = expression.value, amount > 0 else { return nil }
        var current = draft
        current.amount = amount
        return try? EntryStore.preview(current, editing: editingID, in: context)
    }

    @MainActor
    private func resolveKeptCardName(for choice: CardChoice, among availableCards: [AssetSnapshot]) -> String? {
        guard case .asset(let id) = choice,
              !availableCards.contains(where: { $0.id == id }),
              let editingID,
              let card = try? EntryStore.record(editingID, in: context).card,
              card.persistentModelID == id else {
            return nil
        }
        return card.name
    }

    @MainActor
    private func reloadCards() {
        guard let draft else { return }
        do {
            cards = try EntryStore.cards(in: context)
            creditCards = try EntryStore.creditCards(in: context)
            switch draft.card {
            case .asset(let id):
                if !cards.contains(where: { $0.id == id }) {
                    if let editingID,
                       let card = try EntryStore.record(editingID, in: context).card,
                       card.persistentModelID == id {
                        keptCardName = card.name
                    } else {
                        keptCardName = nil
                        self.draft?.card = .none
                    }
                } else {
                    keptCardName = nil
                }
            case .credit(let id):
                keptCardName = nil
                if !creditCards.contains(where: { $0.id == id }) {
                    self.draft?.card = .none
                }
            case .none:
                keptCardName = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true
        maxDate = Date()

        do {
            let availableCards = try EntryStore.cards(in: context)
            var loadedDraft: EntryDraft
            var initialExpression = AmountExpression()
            switch target.mode {
            case .new:
                loadedDraft = try EntryStore.newDraft(in: context)
                if let id = target.cardID {
                    loadedDraft.card = availableCards.contains(where: { $0.id == id }) ? .asset(id) : .none
                }
            case .edit(let id):
                loadedDraft = try EntryStore.draft(for: id, in: context)
            case .review(let snapshot):
                loadedDraft = try EntryStore.draft(for: snapshot.id, in: context)
            #if DEBUG
            case .demoNew:
                loadedDraft = try EntryStore.newDraft(in: context)
                loadedDraft.direction = .outgoing
                loadedDraft.amount = 85_000
                loadedDraft.categoryID = "an-uong"
                loadedDraft.content = "Cơm trưa cùng đồng nghiệp"
                loadedDraft.date = maxDate
            case .demoCalc:
                loadedDraft = try EntryStore.newDraft(in: context)
                loadedDraft.direction = .outgoing
                loadedDraft.categoryID = "an-uong"
                loadedDraft.content = "Bữa trưa cùng đồng nghiệp"
                loadedDraft.date = maxDate
                initialExpression.append("8")
                initialExpression.append("5")
                initialExpression.append("000")
                initialExpression.append(.multiply)
                initialExpression.append("2")
                initialExpression.append(.add)
                initialExpression.append("1")
                initialExpression.append("0")
                initialExpression.append("000")
            #endif
            }

            if loadedDraft.date > maxDate {
                loadedDraft.date = maxDate
            }

            if !initialExpression.isCalculation, let existingAmount = loadedDraft.amount, existingAmount > 0 {
                guard existingAmount <= Portfolio.maximumAmount else { throw EntryError.amount }
                initialExpression = AmountExpression(existingAmount)
            }

            expression = initialExpression
            draft = loadedDraft
            cards = availableCards
            creditCards = try EntryStore.creditCards(in: context)
            categories = try EntryStore.categories(loadedDraft.direction, in: context)
            keptCardName = resolveKeptCardName(for: loadedDraft.card, among: availableCards)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func switchDirection(to newDirection: Direction) {
        guard var current = draft, current.direction != newDirection else { return }
        isContentFocused = false
        current.direction = newDirection
        do {
            let loadedCategories = try EntryStore.categories(newDirection, in: context)
            categories = loadedCategories
            if let existing = current.categoryID,
               !loadedCategories.contains(where: { $0.id == existing }) {
                current.categoryID = nil
            }
            draft = current
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func addCustomCategory() {
        guard let direction = draft?.direction else { return }
        do {
            let created = try EntryStore.addCategory(
                name: newCategoryName,
                direction: direction,
                in: context
            )
            categories = try EntryStore.categories(direction, in: context)
            draft?.categoryID = created.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteCustomCategory(_ category: SpendingCategory) {
        guard let direction = draft?.direction else { return }
        do {
            try EntryStore.deleteCategory(id: category.id, in: context)
            categories = try EntryStore.categories(direction, in: context)
            if draft?.categoryID == category.id {
                draft?.categoryID = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleSaveTapped() {
        guard var finalDraft = draft,
              expression.problem == nil,
              let amount = expression.value,
              amount > 0 else { return }
        isContentFocused = false
        finalDraft.amount = amount
        let now = Date()
        maxDate = now
        if finalDraft.date > now {
            finalDraft.date = now
        }
        draft = finalDraft

        commitSave(accepting: [])
    }

    @MainActor
    private func commitSave(accepting: [EntryWarning]) {
        guard let draft else { return }
        do {
            let savedID = try EntryStore.save(draft, editing: editingID, accepting: accepting, in: context)
            if editingID == nil, let amount = draft.amount {
                let categoryName = categories.first(where: { $0.id == draft.categoryID })?.name
                let cardID: PersistentIdentifier?
                let creditID: PersistentIdentifier?
                switch draft.card {
                case .none: (cardID, creditID) = (nil, nil)
                case .credit(let id): (cardID, creditID) = (nil, id)
                case .asset(let id): (cardID, creditID) = (id, nil)
                }
                let savedRecord = try? NoticeSnapshotQueries.fetchRecord(id: savedID, in: context)
                let snapshot = savedRecord.flatMap(SavedEntrySnapshot.init(record:)) ?? SavedEntrySnapshot(
                    amount: amount,
                    direction: draft.direction,
                    categoryID: draft.categoryID,
                    content: draft.content,
                    date: draft.date,
                    cardID: cardID, creditID: creditID
                )
                QuickEntryRouter.shared.notifyNewEntrySaved(
                    noticeID: savedID,
                    snapshot: snapshot,
                    categoryName: categoryName
                )
            } else {
                editSaveFeedbackCount += 1
            }
            onSaved?()
            dismiss()
        } catch EntryError.confirm {
            do {
                pendingWarnings = try EntryStore.warnings(for: draft, editing: editingID, in: context)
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

private struct QuickEntryAmountHeader: View {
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
            return direction == .incoming ? LedgerColors.moneyIn : LedgerColors.moneyOut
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

private struct QuickEntryCategoryGrid: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var scaledIcon: CGFloat = 32
    private var iconSize: CGFloat { min(scaledIcon, 44) }

    let categories: [SpendingCategory]
    let selectedID: String?
    let builtInIDs: Set<String>
    let onSelect: (String?) -> Void
    let onAdd: () -> Void
    let onRequestDelete: (SpendingCategory) -> Void

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 2 : 6
        return Array(
            repeating: GridItem(.flexible(), spacing: dynamicTypeSize.isAccessibilitySize ? 12 : 4),
            count: count
        )
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .center, spacing: 10) {
            ForEach(categories) { category in
                let isSelected = selectedID == category.id
                let isCustom = !builtInIDs.contains(category.id)
                categoryCell(category, isSelected: isSelected)
                    .contextMenu {
                        if isCustom {
                            Button(role: .destructive) {
                                onRequestDelete(category)
                            } label: {
                                Label("Xóa danh mục", systemImage: "trash")
                            }
                        }
                    }
            }

            addCategoryCell
        }
    }

    private func categoryCell(_ category: SpendingCategory, isSelected: Bool) -> some View {
        let placement: CategoryIcon.CaptionPlacement = dynamicTypeSize.isAccessibilitySize ? .beside : .below
        return Button {
            onSelect(isSelected ? nil : category.id)
        } label: {
            CategoryIcon(
                categoryID: category.id,
                symbol: category.symbol,
                caption: category.name,
                placement: placement,
                size: iconSize,
                isSelected: isSelected,
                captionFont: isSelected ? AppFont.captionStrong : AppFont.caption,
                captionColor: isSelected ? LedgerColors.accent : LedgerColors.secondaryText
            )
            .frame(maxWidth: .infinity, minHeight: 44, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.9))
        .accessibilityLabel(category.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var addCategoryCell: some View {
        Button(action: onAdd) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 10) {
                        addIconBadge
                        Text("Thêm")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    VStack(spacing: 4) {
                        addIconBadge
                        Text("Thêm")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
        .accessibilityLabel("Thêm danh mục mới")
    }

    private var addIconBadge: some View {
        IconTile(symbol: "plus", size: iconSize, tint: LedgerColors.secondaryText)
    }
}

private struct CollapsibleRawNoticeRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let snapshot: NoticeSnapshot
    @Binding var isExpanded: Bool

    private var previewText: String {
        if LedgerFormat.hidesAmounts {
            return LedgerFormat.hiddenRawNoticeText
        }
        let parts = [snapshot.title, snapshot.subtitle, snapshot.body]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isExpanded.toggle()
                    }
                }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "envelope.open")
                        .symbolVariant(.none)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.attention)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Thông báo gốc")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        if !isExpanded, !previewText.isEmpty {
                            Text(verbatim: previewText)
                                .font(AppFont.caption)
                                .foregroundStyle(LedgerColors.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .symbolVariant(.none)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Thông báo gốc")
            .accessibilityValue(isExpanded ? "Đang mở" : previewText)
            .accessibilityHint(isExpanded ? "Chạm để thu gọn" : "Chạm để xem chi tiết")

            if isExpanded {
                if LedgerFormat.hidesAmounts {
                    Text(LedgerFormat.hiddenRawNoticeText)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        if !snapshot.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            rawField(label: "Tiêu đề", value: snapshot.title)
                        }
                        if !snapshot.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            rawField(label: "Phụ đề", value: snapshot.subtitle)
                        }
                        if !snapshot.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            rawField(label: "Nội dung", value: snapshot.body)
                        }
                    }
                    .padding(.bottom, 8)
                }
            }
        }
    }

    private func rawField(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(AppFont.caption)
                .foregroundStyle(LedgerColors.secondaryText)
            Text(verbatim: value)
                .font(AppFont.label)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
