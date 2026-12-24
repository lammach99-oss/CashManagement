import CashCore
import SwiftData
import SwiftUI

struct QuickEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let target: QuickEntryTarget
    let onSaved: (@MainActor () -> Void)?

    @State private var draft: EntryDraft? = nil
    @State private var entry = AmountEntry()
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
    @State private var saveFeedbackCount = 0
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
        case .demoNew:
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
        case .demoNew:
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
        guard draft != nil, let amount = entry.value else { return false }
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
                        VStack(alignment: .leading, spacing: 10) {
                            WalletSegmentedControl(
                                options: [Direction.outgoing, Direction.incoming],
                                selection: currentDraft.direction,
                                title: Self.directionTitle
                            ) { newDirection in
                                switchDirection(to: newDirection)
                            }

                            heroAmountButton(direction: currentDraft.direction)

                            contentInputRow

                            if let reviewSnapshot {
                                CollapsibleRawNoticeRow(
                                    snapshot: reviewSnapshot,
                                    isExpanded: $showRawNotice
                                )
                            }

                            categorySection(selectedID: currentDraft.categoryID)

                            cardSection(
                                direction: currentDraft.direction,
                                selectedCard: currentDraft.card
                            )

                            dateRow
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)

                    VStack(spacing: 8) {
                        if !isContentFocused {
                            AmountKeypad(
                                keyHeight: dynamicTypeSize.isAccessibilitySize ? 52 : 46,
                                onKey: { key in entry.append(key) },
                                onDelete: { entry.deleteLast() }
                            )
                        }

                        saveButton
                    }
                    .padding(.horizontal, 16)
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
        .sensoryFeedback(.impact(weight: .light), trigger: saveFeedbackCount)
        .onAppear {
            loadInitialState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NoticeStore.didChange)) { _ in reloadCards() }
        .onReceive(NotificationCenter.default.publisher(for: AssetStore.didChange)) { _ in reloadCards() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in reloadCards() }
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private func heroAmountButton(direction: Direction) -> some View {
        let amountColor: Color = direction == .incoming ? LedgerColors.moneyIn : LedgerColors.moneyOut
        let displayValue: String
        let foreground: Color
        if let value = entry.value, value > 0 {
            displayValue = LedgerFormat.signedAmount(value, direction: direction)
            foreground = amountColor
        } else {
            displayValue = LedgerFormat.unsignedAmount(0)
            foreground = Color.secondary.opacity(0.6)
        }

        return Button {
            isContentFocused = false
        } label: {
            AmountText(value: displayValue)
                .font(AppFont.hero)
                .foregroundStyle(foreground)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: displayValue)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Số tiền \(direction == .incoming ? "thu" : "chi")")
        .accessibilityValue(displayValue)
        .accessibilityHint("Chạm để hiện bàn phím số")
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
            TextField("Nội dung", text: contentBinding)
                .font(AppFont.body)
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
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Xóa nội dung")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func categorySection(selectedID: String?) -> some View {
        WrappingFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(categories) { category in
                let isSelected = selectedID == category.id
                let isCustom = !Self.builtInIDs.contains(category.id)
                CategoryChipButton(
                    symbol: category.symbol,
                    title: category.name,
                    isSelected: isSelected
                ) {
                    isContentFocused = false
                    draft?.categoryID = isSelected ? nil : category.id
                }
                .contextMenu {
                    if isCustom {
                        Button(role: .destructive) {
                            pendingCategoryDeletion = category
                        } label: {
                            Label("Xóa danh mục", systemImage: "trash")
                        }
                    }
                }
            }

            Button {
                isContentFocused = false
                newCategoryName = ""
                showingAddCategoryAlert = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(AppFont.caption)
                        .accessibilityHidden(true)
                    Text("Thêm")
                        .font(AppFont.labelMedium)
                }
                .foregroundStyle(LedgerColors.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    LedgerColors.accent.opacity(0.12),
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.85))
            .accessibilityLabel("Thêm danh mục mới")
        }
    }

    private func cardSection(direction: Direction, selectedCard: CardChoice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(direction == .outgoing ? "Trừ từ thẻ" : "Cộng vào thẻ")
                .font(AppFont.labelStrong)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    cardChipsContent(selectedCard: selectedCard, fullWidth: true)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        cardChipsContent(selectedCard: selectedCard, fullWidth: false)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func cardChipsContent(selectedCard: CardChoice, fullWidth: Bool) -> some View {
        ForEach(cards) { card in
            let isSelected = selectedCard == .asset(card.id)
            WalletCardChipButton(
                card: card,
                isSelected: isSelected,
                fullWidth: fullWidth
            ) {
                isContentFocused = false
                draft?.card = .asset(card.id)
            }
        }

        let isNoneSelected = selectedCard == .none
        Button {
            isContentFocused = false
            draft?.card = .none
        } label: {
            HStack(spacing: 5) {
                if isNoneSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(AppFont.caption)
                        .accessibilityHidden(true)
                }
                Text("Không đổi ví")
                    .font(AppFont.labelStrong)
                    .fixedSize(horizontal: !fullWidth, vertical: true)
            }
            .foregroundStyle(isNoneSelected ? LedgerColors.onAccent : .primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .background(
                isNoneSelected ? LedgerColors.accent : LedgerColors.surface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                if !isNoneSelected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.88))
        .accessibilityLabel("Không đổi ví")
        .accessibilityAddTraits(isNoneSelected ? .isSelected : [])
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
        .padding(.vertical, 6)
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
                .frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50)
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
            switch target.mode {
            case .new:
                loadedDraft = try EntryStore.newDraft(in: context)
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
            #endif
            }

            if loadedDraft.date > maxDate {
                loadedDraft.date = maxDate
            }

            var initialEntry = AmountEntry()
            if let existingAmount = loadedDraft.amount, existingAmount > 0 {
                guard existingAmount <= Portfolio.maximumAmount else { throw EntryError.amount }
                for ch in String(existingAmount) {
                    initialEntry.append(String(ch))
                }
            }

            entry = initialEntry
            draft = loadedDraft
            cards = try EntryStore.cards(in: context)
            categories = try EntryStore.categories(loadedDraft.direction, in: context)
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
        guard var finalDraft = draft, let amount = entry.value, amount > 0 else { return }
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
            try EntryStore.save(draft, editing: editingID, accepting: accepting, in: context)
            saveFeedbackCount += 1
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

private struct CategoryChipButton: View {
    let symbol: String
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(AppFont.caption)
                    .foregroundStyle(isSelected ? LedgerColors.onAccent : LedgerColors.accent)
                    .accessibilityHidden(true)

                Text(verbatim: title)
                    .font(isSelected ? AppFont.labelStrong : AppFont.labelMedium)
                    .foregroundStyle(isSelected ? LedgerColors.onAccent : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? LedgerColors.accent : LedgerColors.surface,
                in: Capsule()
            )
            .overlay {
                if !isSelected {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.88))
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct WalletCardChipButton: View {
    let card: AssetSnapshot
    let isSelected: Bool
    let fullWidth: Bool
    let action: () -> Void

    private var balanceText: String {
        card.updatedAt != nil ? LedgerFormat.unsignedAmount(card.amount) : "Chưa nhập"
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.onNote)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: card.name)
                        .font(AppFont.labelStrong)
                        .foregroundStyle(LedgerColors.onNote)
                        .lineLimit(fullWidth ? nil : 1)
                        .fixedSize(horizontal: !fullWidth, vertical: true)
                }

                Text(verbatim: balanceText)
                    .font(AppFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.onNote.opacity(0.9))
                    .lineLimit(fullWidth ? nil : 1)
                    .fixedSize(horizontal: !fullWidth, vertical: true)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .background(
                LedgerColors.note(card.colorIndex),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(LedgerColors.onNote, lineWidth: 2)
                        .padding(1)
                }
            }
            .opacity(isSelected ? 1 : 0.78)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.9))
        .accessibilityLabel("\(card.name), \(balanceText)")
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
