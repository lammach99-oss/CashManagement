import CashCore
import SwiftData
import SwiftUI

struct CreditPaySheet: View {
    @State private var amounts = SheetAmounts()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let credit: CreditSnapshot
    let explicitTransfer: Transfer?

    @State private var initialMove: CreditMoveDraft?
    @State private var move: CreditMoveDraft?
    @State private var expression = AmountExpression()
    @State private var initialAmount: Int64?
    @State private var walletCards: [AssetSnapshot] = []
    @State private var maxDate = Date()
    @State private var pendingWarnings: [EntryWarning] = []
    @State private var showingWarningsConfirm = false
    @State private var errorMessage: String?
    @State private var didLoad = false
    @FocusState private var isNoteFocused: Bool

    init(
        credit: CreditSnapshot,
        explicitTransfer: Transfer? = nil
    ) {
        self.credit = credit
        self.explicitTransfer = explicitTransfer
    }

    private var activeTransfer: Transfer {
        move?.transfer ?? explicitTransfer ?? (credit.kind == .lent ? .collect : .payDebt)
    }

    private var sheetTitle: String {
        let verb: String
        switch activeTransfer {
        case .payDebt: verb = "Trả nợ"
        case .borrow: verb = "Vay thêm"
        case .lend: verb = "Cho vay thêm"
        case .collect: verb = "Thu nợ"
        case .betweenCards: return activeTransfer.rawValue
        }
        return "\(verb) \(credit.name)"
    }

    private var walletStripTitle: String {
        activeTransfer.direction == .outgoing ? "Trả từ" : "Nhận vào"
    }

    private var canSave: Bool {
        guard move != nil, !expression.hasPendingOperation, expression.problem == nil, let amount = expression.value else { return false }
        return amount > 0
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private var noteBinding: Binding<String> {
        Binding(
            get: { move?.note ?? "" },
            set: { move?.note = $0 }
        )
    }

    private var dateBinding: Binding<Date> {
        Binding(
            get: { move?.date ?? maxDate },
            set: { move?.date = $0 }
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let currentMove = move {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            amountHeader
                                .padding(.vertical, 16)

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

                            WalletNotesStrip(
                                title: walletStripTitle,
                                cards: walletCards,
                                selectedCard: currentMove.card,
                                preview: walletPreview(for: currentMove.card),
                                onSelect: { choice in
                                    isNoteFocused = false
                                    move?.card = choice
                                }
                            )
                            .padding(.vertical, 2)

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

                            dateRow
                                .padding(.vertical, 2)

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)

                            noteRow
                                .padding(.vertical, 2)

                            Rectangle()
                                .fill(LedgerColors.separator)
                                .frame(height: 0.5)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 10)
                    }
                    .readableColumn()
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollDismissesKeyboard(.interactively)

                    VStack(spacing: 10) {
                        if !isNoteFocused {
                            CalculatorKeypad(
                                keyHeight: dynamicTypeSize.isAccessibilitySize ? 52 : 44,
                                operationsEnabled: expression.canAppendOperation,
                                onKey: { key in expression.append(key) },
                                onOperation: { op in expression.append(op) },
                                onDelete: { expression.deleteLast() },
                                onClear: { expression.clear() }
                            )
                            .disabled(amounts.hidden && initialAmount != nil)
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
            .navigationTitle(sheetTitle)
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
                        isNoteFocused = false
                    }
                }
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onLedgerRefresh {
            if didLoad { reloadCards() } else { loadInitialState() }
        }
        .interactiveDismissDisabled(expression != AmountExpression(initialAmount) || move?.note != initialMove?.note
                                    || move?.date != initialMove?.date || move?.card != initialMove?.card)
        .environment(amounts)
        .holdsSync()
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private var amountHeader: some View {
        ExpressionAmountHeader(
            expression: expression,
            activeColor: .primary,
            accessibilityLabel: "Số tiền \(sheetTitle)",
            masksAmount: amounts.hidden && initialAmount != nil
        ) {
            isNoteFocused = false
        }
    }

    private var dateRow: some View {
        let upperBound = max(maxDate, move?.date ?? maxDate)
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

    private var noteRow: some View {
        HStack(spacing: 8) {
            TextField("Ghi chú", text: noteBinding, prompt: CreditFormat.prompt("Ghi chú"), axis: .vertical)
                .font(AppFont.body)
                .lineLimit(1...3)
                .focused($isNoteFocused)
                .submitLabel(.done)
                .onSubmit {
                    isNoteFocused = false
                }

            if !(move?.note.isEmpty ?? true) {
                Button {
                    move?.note = ""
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
                .accessibilityLabel("Xóa ghi chú")
            }
        }
        .frame(minHeight: 44)
    }

    private var saveButton: some View {
        Button {
            handleSaveTapped()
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
            Text(CreditFormat.warningMessage(pendingWarnings, now: maxDate, hidden: amounts.hidden))
        }
    }

    private func walletPreview(for choice: CardChoice) -> WalletPreview? {
        guard var draft = move, expression.problem == nil, let amount = expression.value, amount > 0 else { return nil }
        draft.amount = amount
        draft.card = choice
        return try? CreditStore.preview(for: draft, in: context)
    }

    @MainActor
    private func loadInitialState() {
        didLoad = true
        maxDate = Date()
        do {
            var loaded = try CreditStore.newMove(for: credit.id, in: context)
            if let explicitTransfer {
                loaded.transfer = explicitTransfer
                if explicitTransfer == .borrow || explicitTransfer == .lend {
                    loaded.amount = nil
                }
            }
            if loaded.date > maxDate {
                loaded.date = maxDate
            }
            if let amount = loaded.amount, amount > 0, amount <= Portfolio.maximumAmount {
                initialAmount = amount
                expression = AmountExpression(amount)
            } else {
                expression = AmountExpression()
            }
            initialMove = loaded
            move = loaded
            walletCards = try EntryStore.cards(in: context)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func reloadCards() {
        maxDate = Date()
        guard let currentMove = move else { return }
        do {
            walletCards = try EntryStore.cards(in: context)
            if case .asset(let id) = currentMove.card, !walletCards.contains(where: { $0.id == id }) {
                move?.card = .none
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func handleSaveTapped() {
        guard var current = move,
              !expression.hasPendingOperation, expression.problem == nil,
              let amount = expression.value,
              amount > 0 else { return }
        isNoteFocused = false
        current.amount = amount
        let now = Date()
        maxDate = now
        if current.date > now {
            current.date = now
        }
        move = current

        do {
            let warnings = try CreditStore.warnings(for: current, in: context)
            if !warnings.isEmpty {
                pendingWarnings = warnings
                showingWarningsConfirm = true
                return
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        commitSave(accepting: [])
    }

    @MainActor
    private func commitSave(accepting: [EntryWarning]) {
        guard canSave, let current = move, let amount = current.amount else { return }
        do {
            let savedID = try CreditStore.record(current, accepting: accepting, in: context)
            QuickEntryRouter.shared.notifyCreditMoveSaved(
                noticeID: savedID,
                title: sheetTitle,
                amount: amount,
                in: context
            )
            dismiss()
        } catch EntryError.confirm {
            do {
                pendingWarnings = try CreditStore.warnings(for: current, in: context)
                Task { @MainActor in showingWarningsConfirm = true }
            } catch {
                errorMessage = error.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
