import CashCore
import SwiftData
import SwiftUI

struct QuickEntrySheet: View {
    @State private var amounts = SheetAmounts()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let target: QuickEntryTarget

    private enum EntryKind: Hashable {
        case outgoing, incoming, move
    }

    @State private var draft: EntryDraft? = nil
    @State private var entryKind: EntryKind = .outgoing
    @State private var expression = AmountExpression()
    @State private var initialDraft: EntryDraft? = nil
    @State private var initialEntryKind: EntryKind = .outgoing
    @State private var initialExpression = AmountExpression()
    @State private var isSaving = false
    @State private var categories: [SpendingCategory] = []
    @State private var cards: [AssetSnapshot] = []
    @State private var creditCards: [CreditSnapshot] = []
    @State private var keptCardName: String? = nil
    @State private var maxDate = Date()
    @State private var isHistoryOnly = false
    @State private var coveredWalletID: PersistentIdentifier?
    @State private var adjustedReceiptDate = false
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
        case .demoNew, .demoCalc, .demoMove:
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
        case .demoNew, .demoCalc, .demoMove:
            return nil
        #endif
        }
    }

    private var allowsMove: Bool {
        editingID == nil
    }

    private var reviewSnapshot: NoticeSnapshot? {
        if case .review(let snapshot) = target.mode {
            return snapshot
        }
        return nil
    }

    private var receiptMarker: String? {
        guard case .payment(_, _, let reference, _, _)? = target.capture?.reading else { return nil }
        return "Mã giao dịch: #\(reference)"
    }

    private var destination: AssetSnapshot? {
        guard case .payment(_, _, _, _, let bank?)? = target.capture?.reading,
              let source = BankSource.momo.profile.mayRepeat, source.profile.feedsAutomatic,
              bank.compare(source.profile.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        else { return nil }
        return cards.first { $0.role == source.profile.wallet }
    }

    private var masksAmount: Bool {
        amounts.hidden && initialExpression.value != nil
    }

    private var needsReview: Bool { receiptMarker != nil && amounts.hidden }

    private var canSave: Bool {
        guard !isSaving, let draft,
              !expression.hasPendingOperation, expression.problem == nil, let amount = expression.value, amount > 0 else {
            return false
        }
        if entryKind == .move {
            guard cards.count >= 2,
                  case .asset(let sourceID) = draft.card,
                  let targetID = draft.targetCardID,
                  sourceID != targetID,
                  cards.contains(where: { $0.id == sourceID }),
                  cards.contains(where: { $0.id == targetID }) else {
                return false
            }
        }
        return true
    }

    private var hasUnsavedChanges: Bool {
        guard didLoad, let draft, let initialDraft else { return false }
        return expression != initialExpression
            || entryKind != initialEntryKind
            || draft.direction != initialDraft.direction
            || draft.content != initialDraft.content
            || draft.categoryID != initialDraft.categoryID
            || draft.card != initialDraft.card
            || draft.targetCardID != initialDraft.targetCardID
            || draft.date != initialDraft.date
    }

    private var amountHeaderColor: Color {
        switch entryKind {
        case .outgoing: return LedgerColors.moneyOut
        case .incoming: return LedgerColors.moneyIn
        case .move: return .primary
        }
    }

    private var amountHeaderAccessibilityLabel: String {
        switch entryKind {
        case .outgoing: return "Số tiền chi"
        case .incoming: return "Số tiền thu"
        case .move: return "Số tiền chuyển"
        }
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
                if let currentDraft = draft {
                    let kindBinding = Binding<EntryKind>(
                        get: { entryKind },
                        set: { newKind in
                            switchKind(to: newKind)
                        }
                    )

                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            Picker("Loại giao dịch", selection: kindBinding) {
                                Text("Chi").tag(EntryKind.outgoing)
                                Text("Thu").tag(EntryKind.incoming)
                                if allowsMove {
                                    Text("Chuyển").tag(EntryKind.move)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .padding(.top, 4)

                            ExpressionAmountHeader(
                                expression: expression,
                                activeColor: amountHeaderColor,
                                accessibilityLabel: amountHeaderAccessibilityLabel,
                                masksAmount: masksAmount
                            ) {
                                isContentFocused = false
                            }
                            .padding(.vertical, 12)

                            contentInputRow
                            receiptDetails(for: currentDraft)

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

                            if entryKind == .move {
                                moveSection(for: currentDraft)
                            } else {
                                QuickEntryCategoryGrid(
                                    categories: categories,
                                    selectedID: currentDraft.categoryID,
                                    builtInIDs: Self.builtInIDs,
                                    pendingDeletion: $pendingCategoryDeletion,
                                    onSelect: { categoryID in
                                        isContentFocused = false
                                        draft?.categoryID = categoryID
                                    },
                                    onAdd: {
                                        isContentFocused = false
                                        newCategoryName = ""
                                        showingAddCategoryAlert = true
                                    },
                                    onConfirmDelete: { category in
                                        deleteCustomCategory(category)
                                    }
                                )
                                .padding(.vertical, 12)

                                Rectangle()
                                    .fill(LedgerColors.separator)
                                    .frame(height: 0.5)

                                if isHistoryOnly {
                                    Text("Chỉ bổ sung lịch sử, không đổi số dư")
                                        .font(AppFont.label)
                                        .padding(.vertical, 12)
                                } else {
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
                                }
                            }

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

                            dateRow
                                .padding(.vertical, 2)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                    }
                    .readableColumn()
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)

                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(height: 0.5)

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
                            .disabled(masksAmount)
                        }

                        saveButton
                    }
                    .frame(maxWidth: ReadableColumn.maxWidth)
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
                ToolbarItem(placement: .topBarTrailing) { amounts.button }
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
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .sensoryFeedback(.success, trigger: editSaveFeedbackCount)
        .onLedgerRefresh {
            if didLoad { reloadChoices() } else { loadInitialState() }
        }
        .interactiveDismissDisabled(hasUnsavedChanges)
        .environment(amounts)
        .holdsSync()
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    @ViewBuilder
    private func moveSection(for currentDraft: EntryDraft) -> some View {
        if cards.count < 2 {
            Text("Cần ít nhất hai thẻ để chuyển tiền giữa các thẻ.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
        } else {
            let sourceID: PersistentIdentifier? = {
                if case .asset(let id) = currentDraft.card { return id }
                return nil
            }()
            let sourceCards = cards.filter { $0.id != currentDraft.targetCardID }
            let targetCards = cards.filter { $0.id != sourceID }
            let targetChoice: CardChoice = currentDraft.targetCardID.map { .asset($0) } ?? .none
            let swapAction: (() -> Void)? = (cards.count == 2 && sourceID != nil && currentDraft.targetCardID != nil)
                ? { swapMoveCards() }
                : nil

            WalletNotesStrip(
                title: "Từ thẻ",
                cards: sourceCards,
                creditCards: [],
                selectedCard: currentDraft.card,
                preview: cardPreview(currentDraft),
                allowsNone: false,
                emptySelectionTitle: "Chọn thẻ",
                onSwap: swapAction,
                onSelect: { choice in
                    isContentFocused = false
                    draft?.card = choice
                    if case .asset(let id) = choice, draft?.targetCardID == id {
                        draft?.targetCardID = nil
                    }
                }
            )
            .padding(.vertical, 2)

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)

            WalletNotesStrip(
                title: "Đến thẻ",
                cards: targetCards,
                creditCards: [],
                selectedCard: targetChoice,
                preview: nil,
                allowsNone: false,
                emptySelectionTitle: "Chọn thẻ",
                onSwap: swapAction,
                onSelect: { choice in
                    isContentFocused = false
                    if case .asset(let id) = choice {
                        draft?.targetCardID = id
                        if draft?.card == .asset(id) {
                            draft?.card = .none
                        }
                    } else {
                        draft?.targetCardID = nil
                    }
                }
            )
            .padding(.vertical, 2)

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)

            Text("Không tính vào thu nhập hay chi tiêu.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
        }
    }

    @ViewBuilder
    private func receiptDetails(for currentDraft: EntryDraft) -> some View {
        if let receiptMarker {
            if adjustedReceiptDate {
                Text("Giờ trên biên lai ở tương lai nên đã dùng giờ hiện tại.")
                    .font(AppFont.label)
            }
            if let coveredWalletID, currentDraft.card == .none || currentDraft.card == .asset(coveredWalletID) {
                Text(currentDraft.card == .none
                     ? "Số dư thẻ đã mới hơn biên lai này nên không trừ thêm."
                     : (currentDraft.direction == .outgoing
                        ? "Thẻ này sẽ bị trừ tiền lần nữa."
                        : "Thẻ này sẽ được cộng tiền lần nữa."))
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }
            Text(amounts.note(receiptMarker))
                .accessibilityLabel(LedgerFormat.spoken(amounts.note(receiptMarker)))
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .padding(.bottom, 8)
            if entryKind == .outgoing, let destination,
               let source = cards.first(where: { $0.role == BankSource.momo.profile.wallet }),
               source.id != coveredWalletID {
                Button("Chuyển từ \(source.name) sang \(destination.name)") {
                    switchKind(to: .move)
                    draft?.card = .asset(source.id)
                    draft?.targetCardID = destination.id
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var masksContent: Bool {
        guard let saved = initialDraft?.content, saved == draft?.content else { return false }
        return amounts.note(saved) != saved
    }

    private var contentBinding: Binding<String> {
        Binding(
            get: { masksContent ? amounts.note(draft?.content ?? "") : draft?.content ?? "" },
            set: { if !masksContent { draft?.content = $0 } }
        )
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: { draft?.date ?? maxDate },
            set: { date in
                draft?.date = date
                if receiptMarker != nil {
                    do { try refreshReceiptCoverage(at: date, among: cards) }
                    catch { errorMessage = error.localizedDescription }
                }
            }
        )
    }

    private var contentInputRow: some View {
        HStack(spacing: 8) {
            TextField("Nội dung", text: contentBinding, axis: .vertical)
                .disabled(masksContent)
                .font(AppFont.body)
                .lineLimit(1...3)
                .focused($isContentFocused)
                .submitLabel(.done)
                .onSubmit {
                    isContentFocused = false
                }

            if !masksContent && !(draft?.content.isEmpty ?? true) {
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
            if needsReview { amounts.reveal() } else { handleSaveTapped() }
        } label: {
            SheetActionLabel(title: needsReview ? "Hiện số để kiểm tra" : "Lưu")
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
        .disabled(!needsReview && !canSave)
        .confirmationDialog(
            "Xác nhận lưu giao dịch",
            isPresented: $showingWarningsConfirm,
            titleVisibility: .visible
        ) {
            Button(CreditFormat.warningButton(pendingWarnings)) {
                confirmSave()
            }
            Button("Hủy", role: .cancel) {
                pendingWarnings = []
                isSaving = false
            }
        } message: {
            Text(CreditFormat.warningMessage(pendingWarnings, now: maxDate, hidden: amounts.hidden))
        }
    }

    private func duplicateSummary(_ notice: NoticeSnapshot) -> String {
        let time = LedgerFormat.lastSyncDateTime(notice.receivedAt, now: maxDate, calendar: LedgerFormat.calendar)
        return "\(amounts.note(notice.rowTitle(hidingAmounts: amounts.hidden))) (\(notice.sourceName), \(time))"
    }

    private func cardPreview(_ draft: EntryDraft) -> WalletPreview? {
        guard expression.problem == nil, let amount = expression.value, amount > 0 else { return nil }
        var current = draft
        current.amount = amount
        if entryKind == .move {
            if current.targetCardID == nil, case .asset(let id) = current.card,
               let source = cards.first(where: { $0.id == id }), amount > source.amount {
                return .missing(amount - source.amount)
            }
            current.direction = .outgoing
            current.categoryID = nil
        } else {
            current.targetCardID = nil
        }
        do {
            return try EntryStore.preview(current, editing: editingID, in: context)
        } catch EntryError.insufficient {
            guard case .asset(let id) = current.card, let source = cards.first(where: { $0.id == id }),
                  amount > source.amount else { return nil }
            return .missing(amount - source.amount)
        } catch {
            return nil
        }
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

    // A wallet selected before the balance covered the receipt needs a fresh choice.
    @discardableResult
    private func refreshReceiptCoverage(at date: Date, among choices: [AssetSnapshot]) throws -> Bool {
        let receipt = try EntryStore.receiptCard(at: date, in: context)
        let covered = receipt.covered ? choices.first { $0.role == .cash }?.id : nil
        let changed = covered != coveredWalletID
        coveredWalletID = covered
        guard changed, let covered, draft?.card == .asset(covered) else { return false }
        draft?.card = .none
        return true
    }

    @MainActor
    private func reloadChoices() {
        maxDate = Date()
        guard let draft else { return }
        do {
            categories = try EntryStore.categories(draft.direction, in: context)
            cards = try EntryStore.cards(in: context)
            creditCards = try EntryStore.creditCards(in: context)
            if receiptMarker != nil { try refreshReceiptCoverage(at: draft.date, among: cards) }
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
                if entryKind == .move || !creditCards.contains(where: { $0.id == id }) {
                    self.draft?.card = .none
                }
            case .none:
                keptCardName = nil
            }
            if let targetID = self.draft?.targetCardID,
               !cards.contains(where: { $0.id == targetID }) || self.draft?.card == .asset(targetID) {
                self.draft?.targetCardID = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func loadInitialState() {
        didLoad = true
        maxDate = Date()

        do {
            if receiptMarker != nil { try ScreenCapture.requireAvailable() }
            let availableCards = try EntryStore.cards(in: context)
            var loadedDraft: EntryDraft
            var initialExpr = AmountExpression()
            var loadedKind: EntryKind = .outgoing
            switch target.mode {
            case .new:
                if case .payment(let amount, let date, let reference, let receiver, _)? = target.capture?.reading {
                    adjustedReceiptDate = date > maxDate
                    let receipt = try EntryStore.receiptCard(at: min(date, maxDate), in: context)
                    coveredWalletID = receipt.covered ? availableCards.first { $0.role == .cash }?.id : nil
                    loadedDraft = EntryDraft(amount: amount, content: receiver, date: date, card: receipt.card,
                                             syncID: EntryStore.stableID("receipt\n" + reference))
                } else {
                    loadedDraft = try EntryStore.newDraft(in: context)
                }
                if receiptMarker == nil, let id = target.cardID {
                    loadedDraft.card = availableCards.contains(where: { $0.id == id }) ? .asset(id) : .none
                }
                loadedKind = loadedDraft.direction == .incoming ? .incoming : .outgoing
            case .edit(let id):
                isHistoryOnly = try EntryStore.record(id, in: context).isHistoryOnly
                loadedDraft = try EntryStore.draft(for: id, in: context)
                loadedKind = loadedDraft.direction == .incoming ? .incoming : .outgoing
            case .review(let snapshot):
                isHistoryOnly = try snapshot.isHistoryOnly(in: context)
                loadedDraft = try EntryStore.draft(for: snapshot.id, in: context)
                loadedKind = loadedDraft.direction == .incoming ? .incoming : .outgoing
            #if DEBUG
            case .demoNew:
                loadedDraft = try EntryStore.newDraft(in: context)
                loadedDraft.direction = .outgoing
                loadedDraft.amount = 85_000
                loadedDraft.categoryID = "an-uong"
                loadedDraft.content = "Cơm trưa cùng đồng nghiệp"
                loadedDraft.date = maxDate
                loadedKind = .outgoing
            case .demoCalc:
                loadedDraft = try EntryStore.newDraft(in: context)
                loadedDraft.direction = .outgoing
                loadedDraft.categoryID = "an-uong"
                loadedDraft.content = "Bữa trưa cùng đồng nghiệp"
                loadedDraft.date = maxDate
                initialExpr.append("8")
                initialExpr.append("5")
                initialExpr.append("000")
                initialExpr.append(.multiply)
                initialExpr.append("2")
                initialExpr.append(.add)
                initialExpr.append("1")
                initialExpr.append("0")
                initialExpr.append("000")
                loadedKind = .outgoing
            case .demoMove:
                loadedDraft = try EntryStore.newDraft(in: context)
                loadedDraft.direction = .outgoing
                loadedDraft.amount = 1_500_000
                loadedDraft.content = "Chuyển sang ví chi tiêu"
                loadedDraft.date = maxDate
                let source = availableCards.first(where: { $0.role == .automatic }) ?? availableCards.first
                let destination = availableCards.first(where: { $0.role == .cash && $0.id != source?.id })
                    ?? availableCards.first(where: { $0.id != source?.id })
                if let source, let destination {
                    loadedDraft.card = .asset(source.id)
                    loadedDraft.targetCardID = destination.id
                }
                loadedKind = .move
            #endif
            }

            if loadedDraft.date > maxDate {
                loadedDraft.date = maxDate
            }

            if !initialExpr.isCalculation, let existingAmount = loadedDraft.amount, existingAmount > 0 {
                guard existingAmount <= Portfolio.maximumAmount else { throw EntryError.amount }
                initialExpr = AmountExpression(existingAmount)
            }

            expression = initialExpr
            initialExpression = initialExpr
            entryKind = loadedKind
            initialEntryKind = loadedKind
            draft = loadedDraft
            initialDraft = loadedDraft
            cards = availableCards
            creditCards = try EntryStore.creditCards(in: context)
            categories = try EntryStore.categories(loadedDraft.direction, in: context)
            keptCardName = resolveKeptCardName(for: loadedDraft.card, among: availableCards)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func switchKind(to newKind: EntryKind) {
        guard var current = draft, entryKind != newKind else { return }
        isContentFocused = false
        switch newKind {
        case .outgoing, .incoming:
            let newDirection: Direction = newKind == .incoming ? .incoming : .outgoing
            current.direction = newDirection
            current.targetCardID = nil
            do {
                let loadedCategories = try EntryStore.categories(newDirection, in: context)
                categories = loadedCategories
                if let existing = current.categoryID,
                   !loadedCategories.contains(where: { $0.id == existing }) {
                    current.categoryID = nil
                }
                draft = current
                entryKind = newKind
            } catch {
                errorMessage = error.localizedDescription
            }
        case .move:
            current.direction = .outgoing
            if case .asset(let id) = current.card, cards.contains(where: { $0.id == id }) {
                // Keep valid source asset card.
            } else if coveredWalletID != nil {
                current.card = .none
            } else {
                current.card = cards.first.map { .asset($0.id) } ?? .none
            }
            if let targetID = current.targetCardID,
               cards.contains(where: { $0.id == targetID }),
               CardChoice.asset(targetID) != current.card {
                // Keep valid destination card.
            } else {
                current.targetCardID = nil
            }
            keptCardName = nil
            draft = current
            entryKind = .move
        }
    }

    @MainActor
    private func swapMoveCards() {
        guard var current = draft,
              case .asset(let sourceID) = current.card,
              let targetID = current.targetCardID else { return }
        isContentFocused = false
        current.card = .asset(targetID)
        current.targetCardID = sourceID
        draft = current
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
            draft?.categoryID = created.id
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteCustomCategory(_ category: SpendingCategory) {
        do {
            try EntryStore.deleteCategory(id: category.id, in: context)
            if draft?.categoryID == category.id {
                draft?.categoryID = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleSaveTapped() {
        guard !needsReview, canSave,
              var finalDraft = draft,
              !expression.hasPendingOperation, expression.problem == nil,
              let amount = expression.value,
              amount > 0 else { return }
        isSaving = true
        isContentFocused = false
        finalDraft.amount = amount
        if entryKind == .move {
            finalDraft.direction = .outgoing
            finalDraft.categoryID = nil
        } else {
            finalDraft.targetCardID = nil
        }
        let now = Date()
        maxDate = now
        if finalDraft.date > now {
            finalDraft.date = now
        }
        draft = finalDraft

        commitSave(accepting: [])
    }

    @MainActor
    private func confirmSave() {
        guard canSave, !needsReview, !pendingWarnings.isEmpty else { return }
        isSaving = true
        let accepted = pendingWarnings
        pendingWarnings = []
        commitSave(accepting: accepted)
    }

    @MainActor
    private func commitSave(accepting: [EntryWarning]) {
        guard let draft else { return }
        do {
            if receiptMarker != nil, try refreshReceiptCoverage(at: draft.date, among: EntryStore.cards(in: context)) {
                isSaving = false
                errorMessage = "Số dư thẻ đã tính biên lai này. Hãy kiểm tra lại thẻ trước khi lưu."
                return
            }
            let savedID = try EntryStore.save(draft, editing: editingID, accepting: accepting,
                                              receiptMarker: receiptMarker, in: context)
            if editingID == nil, let amount = draft.amount {
                let categoryName: String? = entryKind == .move
                    ? Transfer.betweenCards.rawValue
                    : categories.first(where: { $0.id == draft.categoryID })?.name
                let cardID: PersistentIdentifier?
                let creditID: PersistentIdentifier?
                switch draft.card {
                case .none: (cardID, creditID) = (nil, nil)
                case .credit(let id): (cardID, creditID) = (nil, id)
                case .asset(let id): (cardID, creditID) = (id, nil)
                }
                let savedRecord = try? NoticeSnapshotQueries.fetchRecord(id: savedID, in: context)
                let snapshot = savedRecord.map(NoticeSnapshot.init) ?? NoticeSnapshot(id: savedID,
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
            dismiss()
        } catch EntryError.duplicateReceipt(let prior) {
            isSaving = false
            errorMessage = "Đã ghi mã giao dịch này: \(duplicateSummary(prior))."
        } catch EntryError.confirm {
            do {
                let warnings = try EntryStore.warnings(for: draft, editing: editingID, in: context)
                guard !warnings.isEmpty else {
                    isSaving = false
                    return
                }
                // Let the previous confirmation dismiss before presenting a changed warning.
                Task { @MainActor in
                    isSaving = false
                    pendingWarnings = warnings
                    showingWarningsConfirm = true
                }
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        } catch {
            isSaving = false
            errorMessage = error.localizedDescription
        }
    }
}

struct ExpressionAmountHeader: View {
    @Environment(SheetAmounts.self) private var amounts: SheetAmounts?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let expression: AmountExpression
    let activeColor: Color
    let accessibilityLabel: String
    var masksAmount: Bool = false
    var onTap: (() -> Void)? = nil

    private var problemMessage: String? {
        guard !masksAmount, let problem = expression.problem else { return nil }
        switch problem {
        case .divisionByZero: return "Không chia được cho 0"
        case .negative: return "Kết quả nhỏ hơn 0"
        case .tooLarge: return "Số quá lớn"
        }
    }

    private var displayValue: String {
        if masksAmount {
            return LedgerFormat.maskedAmount
        }
        if expression.problem != nil {
            return "\u{2013}"
        }
        if let value = expression.value, value > 0 {
            return LedgerFormat.unsignedAmount(value)
        }
        return LedgerFormat.unsignedAmount(0)
    }

    private var heroColor: Color {
        if masksAmount {
            return activeColor
        }
        if expression.problem != nil {
            return LedgerColors.secondaryText
        }
        if let value = expression.value, value > 0 {
            return activeColor
        }
        return LedgerColors.secondaryText
    }

    private var accessibilityValueText: String {
        if masksAmount {
            return LedgerFormat.maskedAmountSpoken
        }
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
        let spokenExpression = tokens.map { operatorWords[$0] ?? $0 }.joined(separator: " ")

        var parts = [spokenExpression, problemMessage ?? displayValue]
        if expression.hasPendingOperation {
            parts.append("đang chờ số tiếp theo")
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        if let onTap {
            Button {
                if masksAmount { amounts?.reveal() }
                onTap()
            } label: {
                amountStack
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(accessibilityValueText)
            .accessibilityHint(masksAmount ? "Chạm để hiện số tiền" : "Chạm để hiện bàn phím số")
        } else {
            amountStack
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(accessibilityValueText)
        }
    }

    private var amountStack: some View {
        VStack(spacing: 4) {
            if let problemMessage {
                Text(verbatim: problemMessage)
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.moneyOut)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.center)
            } else if !masksAmount && expression.isCalculation {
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
}

private struct QuickEntryCategoryGrid: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var scaledIcon: CGFloat = 32
    private var iconSize: CGFloat { min(scaledIcon, 44) }

    let categories: [SpendingCategory]
    let selectedID: String?
    let builtInIDs: Set<String>
    @Binding var pendingDeletion: SpendingCategory?
    let onSelect: (String?) -> Void
    let onAdd: () -> Void
    let onConfirmDelete: (SpendingCategory) -> Void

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
                let isConfirmingDelete = Binding<Bool>(
                    get: { pendingDeletion?.id == category.id },
                    set: { if !$0 && pendingDeletion?.id == category.id { pendingDeletion = nil } }
                )
                categoryCell(category, isSelected: isSelected)
                    .contextMenu {
                        if isCustom {
                            Button(role: .destructive) {
                                pendingDeletion = category
                            } label: {
                                Label("Xóa danh mục", systemImage: "trash")
                            }
                        }
                    }
                    .confirmationDialog(
                        "Xóa danh mục này?",
                        isPresented: isConfirmingDelete,
                        titleVisibility: .visible
                    ) {
                        Button("Xóa danh mục", role: .destructive) {
                            onConfirmDelete(category)
                        }
                        Button("Hủy", role: .cancel) {}
                    } message: {
                        if isConfirmingDelete.wrappedValue {
                            Text(CategoryRuleStore.deletionMessage(for: category, in: context))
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
    @Environment(SheetAmounts.self) private var amounts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let snapshot: NoticeSnapshot
    @Binding var isExpanded: Bool

    private var previewText: String {
        if amounts.hidden {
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
                if amounts.hidden {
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
