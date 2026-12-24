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
    @State private var editingCardContext: EditingCardContext? = nil
    @State private var categories: [SpendingCategory] = []
    @State private var cards: [AssetSnapshot] = []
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
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            WalletSegmentedControl(
                                options: [Direction.outgoing, Direction.incoming],
                                selection: currentDraft.direction,
                                title: Self.directionTitle
                            ) { newDirection in
                                switchDirection(to: newDirection)
                            }

                            QuickEntryAmountHeader(
                                direction: currentDraft.direction,
                                expression: expression
                            ) {
                                isContentFocused = false
                            }

                            contentInputRow

                            if let reviewSnapshot {
                                CollapsibleRawNoticeRow(
                                    snapshot: reviewSnapshot,
                                    isExpanded: $showRawNotice
                                )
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

                            QuickEntryWalletNotesRow(
                                direction: currentDraft.direction,
                                cards: cards,
                                selectedCard: currentDraft.card,
                                previewForCard: { card in
                                    cardPreview(for: card, direction: currentDraft.direction)
                                },
                                onSelect: { choice in
                                    isContentFocused = false
                                    draft?.card = choice
                                }
                            )

                            dateRow
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 8)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)

                    VStack(spacing: 8) {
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
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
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
                    Image(systemName: "xmark.circle.fill")
                        .font(AppFont.body)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -6)
                .padding(.trailing, -6)
                .accessibilityLabel("Xóa nội dung")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private var dateRow: some View {
        let upperBound = max(maxDate, draft?.date ?? maxDate)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ngày")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
                    DatePicker(
                        "Ngày",
                        selection: dateBinding,
                        in: ...upperBound,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                }
            } else {
                HStack(spacing: 8) {
                    Text("Ngày")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.secondary)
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
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private var saveButton: some View {
        Button {
            handleSaveTapped()
        } label: {
            Text("Lưu")
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.onAccent)
                .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)
                .background(
                    canSave ? LedgerColors.action : LedgerColors.action.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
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
                return "Thẻ \(card) chỉ còn \(LedgerFormat.unsignedAmount(balance)). Lưu và đưa thẻ về 0\u{00A0}₫?"
            }
        }.joined(separator: "\n")
    }

    private func cardPreview(for card: AssetSnapshot, direction: Direction) -> WalletNotePreview? {
        guard expression.problem == nil, let amount = expression.value, amount > 0 else {
            return nil
        }
        var previous: Int64 = 0
        var shortfall: Int64 = 0
        if let editCtx = editingCardContext, editCtx.cardID == card.id {
            if editCtx.isCorrected {
                return nil
            }
            previous = editCtx.delta
            shortfall = editCtx.shortfall
        }
        let baseBalance: Int64 = card.updatedAt != nil ? card.amount : 0
        guard let effect = CardEffect(
            balance: baseBalance,
            amount: amount,
            direction: direction,
            replacing: previous,
            shortfall: shortfall
        ) else {
            return nil
        }
        if effect.notEnough {
            let missing: Int64
            if direction == .outgoing {
                missing = Int64(clamping: Int128(amount) + Int128(effect.delta) + Int128(effect.shortfall))
            } else {
                missing = effect.shortfall
            }
            return .shortfall(missing)
        }
        return .remaining(effect.balance)
    }

    @MainActor
    private func reloadCards() {
        guard let draft else { return }
        do {
            cards = try EntryStore.cards(in: context)
            if case .asset(let id) = draft.card, !cards.contains(where: { $0.id == id }) {
                self.draft?.card = .none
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
            var loadedDraft: EntryDraft
            var initialExpression = AmountExpression()
            switch target.mode {
            case .new:
                loadedDraft = try EntryStore.newDraft(in: context)
            case .edit(let id):
                loadedDraft = try EntryStore.draft(for: id, in: context)
                editingCardContext = loadEditingCardContext(for: id)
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
            cards = try EntryStore.cards(in: context)
            categories = try EntryStore.categories(loadedDraft.direction, in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func loadEditingCardContext(for id: PersistentIdentifier) -> EditingCardContext? {
        guard let record = try? NoticeSnapshotQueries.fetchRecord(id: id, in: context),
              record.isManual,
              let card = record.card else {
            return nil
        }
        let bank = card.isAutomatic ? (try? AssetStore.bankBalance(in: context)) : nil
        let isCorrected: Bool
        if let entered = record.enteredAt {
            isCorrected = CardEffect.corrected(since: entered, typedAt: card.lastTypedAt, bankAt: bank?.date)
        } else {
            isCorrected = true
        }
        return EditingCardContext(
            cardID: card.persistentModelID,
            delta: record.cardDelta,
            shortfall: card.shortfall,
            isCorrected: isCorrected
        )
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
                switch draft.card {
                case .none: cardID = nil
                case .asset(let id): cardID = id
                }
                let savedRecord = try? NoticeSnapshotQueries.fetchRecord(id: savedID, in: context)
                let snapshot = savedRecord.flatMap(SavedEntrySnapshot.init(record:)) ?? SavedEntrySnapshot(
                    amount: amount,
                    direction: draft.direction,
                    categoryID: draft.categoryID,
                    content: draft.content,
                    date: draft.date,
                    cardID: cardID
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

    private static func directionTitle(for direction: Direction) -> String {
        switch direction {
        case .outgoing: return "Chi"
        case .incoming: return "Thu"
        }
    }
}

private struct EditingCardContext {
    let cardID: PersistentIdentifier
    let delta: Int64
    let shortfall: Int64
    let isCorrected: Bool
}

private enum WalletNotePreview: Equatable {
    case remaining(Int64)
    case shortfall(Int64)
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
            return LedgerFormat.signedAmount(value, direction: direction)
        }
        return LedgerFormat.unsignedAmount(0)
    }

    private var heroColor: Color {
        if expression.problem != nil {
            return Color.secondary
        }
        if let value = expression.value, value > 0 {
            return direction == .incoming ? LedgerColors.moneyIn : LedgerColors.moneyOut
        }
        return Color.secondary.opacity(0.6)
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
            VStack(spacing: 2) {
                if let problemMessage {
                    Text(verbatim: problemMessage)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.attention)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                } else if expression.isCalculation {
                    Text(verbatim: expression.text(LedgerFormat.plainAmount))
                        .font(AppFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(LedgerColors.expressionText)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.head)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.center)
                }

                AmountText(value: displayValue)
                    .font(AppFont.hero)
                    .foregroundStyle(heroColor)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: displayValue)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 2)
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
    @ScaledMetric(relativeTo: .body) private var scaledIcon: CGFloat = 36
    private var iconSize: CGFloat { min(scaledIcon, 48) }

    let categories: [SpendingCategory]
    let selectedID: String?
    let builtInIDs: Set<String>
    let onSelect: (String?) -> Void
    let onAdd: () -> Void
    let onRequestDelete: (SpendingCategory) -> Void

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 2 : 6
        return Array(repeating: GridItem(.flexible(), spacing: dynamicTypeSize.isAccessibilitySize ? 8 : 4), count: count)
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .center, spacing: 8) {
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
                showsSelectionRing: true,
                captionFont: isSelected ? AppFont.captionStrong : AppFont.caption,
                captionColor: .primary
            )
            .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .center)
            .padding(dynamicTypeSize.isAccessibilitySize ? 6 : 0)
            .background {
                if dynamicTypeSize.isAccessibilitySize {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LedgerColors.surface)
                }
            }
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
                            .foregroundStyle(LedgerColors.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                    .background(
                        LedgerColors.surface,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                } else {
                    VStack(spacing: 4) {
                        addIconBadge
                        Text("Thêm")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.accent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
        .accessibilityLabel("Thêm danh mục mới")
    }

    private var addIconBadge: some View {
        Image(systemName: "plus")
            .font(.system(size: iconSize * 0.45, weight: .semibold))
            .foregroundStyle(LedgerColors.accent)
            .frame(width: iconSize, height: iconSize)
            .background(
                LedgerColors.accent.opacity(0.14),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .frame(width: iconSize + 6, height: iconSize + 6)
            .accessibilityHidden(true)
    }
}

private struct QuickEntryWalletNotesRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let direction: Direction
    let cards: [AssetSnapshot]
    let selectedCard: CardChoice
    let previewForCard: (AssetSnapshot) -> WalletNotePreview?
    let onSelect: (CardChoice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(direction == .outgoing ? "Trả bằng" : "Nhận vào")
                .font(AppFont.labelStrong)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    notesContent(fullWidth: true)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            notesContent(fullWidth: false)
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        .padding(.horizontal, 2)
                    }
                    .scrollClipDisabled()
                    .onAppear {
                        Task { @MainActor in
                            proxy.scrollTo(selectedCard, anchor: .center)
                        }
                    }
                    .onChange(of: cards) { _, _ in
                        proxy.scrollTo(selectedCard, anchor: .center)
                    }
                    .onChange(of: selectedCard) { _, newChoice in
                        if reduceMotion {
                            proxy.scrollTo(newChoice, anchor: .center)
                        } else {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                proxy.scrollTo(newChoice, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func notesContent(fullWidth: Bool) -> some View {
        ForEach(cards) { card in
            let choice = CardChoice.asset(card.id)
            let isSelected = selectedCard == choice
            WalletNoteButton(
                card: card,
                isSelected: isSelected,
                preview: isSelected ? previewForCard(card) : nil,
                fullWidth: fullWidth
            ) {
                onSelect(choice)
            }
            .id(choice)
        }

        let isNoneSelected = selectedCard == .none
        RecordOnlyNoteButton(
            isSelected: isNoneSelected,
            fullWidth: fullWidth
        ) {
            onSelect(.none)
        }
        .id(CardChoice.none)
    }
}

private struct WalletNoteButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let card: AssetSnapshot
    let isSelected: Bool
    let preview: WalletNotePreview?
    let fullWidth: Bool
    let action: () -> Void

    private var balanceText: String {
        card.updatedAt != nil ? LedgerFormat.unsignedAmount(card.amount) : "Chưa nhập"
    }

    private var voiceOverValue: String {
        switch preview {
        case .remaining(let remaining):
            return "Còn \(LedgerFormat.unsignedAmount(remaining))"
        case .shortfall(let missing):
            return "Thiếu \(LedgerFormat.unsignedAmount(missing))"
        case nil:
            return balanceText
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 4) {
                    Text(verbatim: card.name)
                        .font(AppFont.labelStrong)
                        .foregroundStyle(LedgerColors.onNote)
                        .lineLimit(fullWidth ? nil : 1)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: fullWidth)

                    Spacer(minLength: 4)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.onNote)
                            .accessibilityHidden(true)
                    }
                }

                Spacer(minLength: 0)

                bottomLine
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(
                width: fullWidth ? nil : 136,
                height: fullWidth ? nil : 64,
                alignment: .leading
            )
            .frame(
                maxWidth: fullWidth ? .infinity : nil,
                minHeight: 64,
                alignment: .leading
            )
            .background {
                ZStack {
                    LedgerColors.note(card.colorIndex)
                    GuillochePattern(colorIndex: card.colorIndex)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(LedgerColors.onNote.opacity(0.9), lineWidth: 1.5)
                }
            }
            .shadow(
                color: isSelected ? LedgerColors.noteShadow : .clear,
                radius: isSelected ? 8 : 0,
                x: 0,
                y: isSelected ? 6 : 0
            )
            .offset(y: (isSelected && !fullWidth && !reduceMotion) ? -6 : 0)
            .animation(
                reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.25),
                value: isSelected
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.92))
        .accessibilityLabel("\(card.name), \(voiceOverValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var bottomLine: some View {
        switch preview {
        case .remaining(let remaining):
            let text = "Còn \(LedgerFormat.unsignedAmount(remaining))"
            Text(verbatim: text)
                .font(AppFont.captionStrong)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onNote)
                .lineLimit(fullWidth ? nil : 1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: fullWidth)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: text)

        case .shortfall(let missing):
            let text = "Thiếu \(LedgerFormat.unsignedAmount(missing))"
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(AppFont.axis)
                    .accessibilityHidden(true)
                Text(verbatim: text)
                    .font(AppFont.captionStrong)
                    .monospacedDigit()
                    .lineLimit(fullWidth ? nil : 1)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: false, vertical: fullWidth)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: text)
            }
            .foregroundStyle(LedgerColors.onNote)

        case nil:
            Text(verbatim: balanceText)
                .font(AppFont.caption)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onNote.opacity(0.9))
                .lineLimit(fullWidth ? nil : 1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: fullWidth)
        }
    }
}

private struct RecordOnlyNoteButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isSelected: Bool
    let fullWidth: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 4) {
                    Text("Chỉ ghi lại")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(isSelected ? LedgerColors.accent : .primary)
                        .lineLimit(fullWidth ? nil : 1)
                        .minimumScaleFactor(0.85)
                        .fixedSize(horizontal: false, vertical: fullWidth)

                    Spacer(minLength: 4)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.accent)
                            .accessibilityHidden(true)
                    }
                }

                Spacer(minLength: 0)

                Text("Ví giữ nguyên")
                    .font(AppFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(fullWidth ? nil : 1)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: fullWidth)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(
                width: fullWidth ? nil : 136,
                height: fullWidth ? nil : 64,
                alignment: .leading
            )
            .frame(
                maxWidth: fullWidth ? .infinity : nil,
                minHeight: 64,
                alignment: .leading
            )
            .background(
                LedgerColors.surface,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected ? LedgerColors.accent : Color.primary.opacity(0.18),
                        style: StrokeStyle(lineWidth: isSelected ? 1.5 : 1, dash: [5, 4])
                    )
            }
            .shadow(
                color: isSelected ? LedgerColors.noteShadow : .clear,
                radius: isSelected ? 8 : 0,
                x: 0,
                y: isSelected ? 6 : 0
            )
            .offset(y: (isSelected && !fullWidth && !reduceMotion) ? -6 : 0)
            .animation(
                reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.25),
                value: isSelected
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.92))
        .accessibilityLabel("Chỉ ghi lại, ví giữ nguyên")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct CollapsibleRawNoticeRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let snapshot: NoticeSnapshot
    @Binding var isExpanded: Bool

    private var previewText: String {
        let parts = [snapshot.title, snapshot.subtitle, snapshot.body]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.attention)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Thông báo gốc")
                            .font(AppFont.labelStrong)
                            .foregroundStyle(.primary)
                        if !isExpanded, !previewText.isEmpty {
                            Text(verbatim: previewText)
                                .font(AppFont.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(AppFont.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Thông báo gốc")
            .accessibilityValue(isExpanded ? "Đang mở" : previewText)
            .accessibilityHint(isExpanded ? "Chạm để thu gọn" : "Chạm để xem chi tiết")

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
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
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func rawField(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(AppFont.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(AppFont.label)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
