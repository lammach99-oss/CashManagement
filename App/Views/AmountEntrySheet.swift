import CashCore
import SwiftData
import SwiftUI

struct AmountSheetTarget: Identifiable {
    let id: PersistentIdentifier
    let asset: AssetSnapshot
    let prefill: String?
    let initialInputMode: SheetInputMode?

    init(
        asset: AssetSnapshot,
        prefill: String? = nil,
        initialInputMode: SheetInputMode? = nil
    ) {
        self.id = asset.id
        self.asset = asset
        self.prefill = prefill
        self.initialInputMode = initialInputMode
    }
}

struct AmountEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let latest: AssetSnapshot?
    let onSave: @MainActor (PersistentIdentifier, Int64, EntryMode, Int64?) throws -> Void
    let onSaveHoldings: @MainActor (PersistentIdentifier, [Holding], Int64?) throws -> Void
    let onRename: @MainActor (PersistentIdentifier, String) throws -> AssetSnapshot
    let onDelete: @MainActor (PersistentIdentifier) throws -> Void

    @State private var amounts = SheetAmounts()
    @State private var opening: AssetSnapshot
    @State private var pendingReplacement: AssetSnapshot?
    @State private var asset: AssetSnapshot
    @State private var inputMode: SheetInputMode
    @State private var mode: EntryMode = .set
    @State private var hasCapital: Bool?
    @State private var moved = false
    @State private var payment = CoinPayment()
    @State private var entry: AmountEntry
    @State private var quantityCategory: QuantityCategory
    @State private var goldText: String
    @State private var coinRows: [CoinEntryRow]
    @State private var showingCoinPicker = false
    @State private var goldHistoryTarget: GoldHistorySheetTarget?
    @State private var showingRenameAlert = false
    @State private var renameText = ""
    @State private var showingDeleteConfirm = false
    @State private var errorMessage: String?
    @State private var referenceNow = Date()
    @FocusState private var focusedField: QuantityFieldFocus?

    private struct Input: Equatable {
        let mode: SheetInputMode
        let operation: EntryMode
        let entry: AmountEntry
        let category: QuantityCategory
        let gold: String
        let coins: [CoinEntryRow]
    }

    private let initial: Input
    private var edited: Bool {
        !payment.text.isEmpty || initial != Input(mode: inputMode, operation: mode, entry: entry,
                                               category: quantityCategory, gold: goldText, coins: coinRows)
    }

    private var priceStore: PriceStore { PriceStore.shared }

    init(
        target: AmountSheetTarget,
        latest: AssetSnapshot?,
        onSave: @escaping @MainActor (PersistentIdentifier, Int64, EntryMode, Int64?) throws -> Void,
        onSaveHoldings: @escaping @MainActor (PersistentIdentifier, [Holding], Int64?) throws -> Void,
        onRename: @escaping @MainActor (PersistentIdentifier, String) throws -> AssetSnapshot,
        onDelete: @escaping @MainActor (PersistentIdentifier) throws -> Void
    ) {
        self.latest = latest
        self.onSave = onSave
        self.onSaveHoldings = onSaveHoldings
        self.onRename = onRename
        self.onDelete = onDelete
        _asset = State(initialValue: target.asset)
        _opening = State(initialValue: target.asset)

        let resolvedInputMode: SheetInputMode
        if target.asset.usesGoldTrades {
            resolvedInputMode = .quantity
        } else if target.asset.isAutomatic || target.asset.role == .cash {
            resolvedInputMode = .amount
        } else if let explicit = target.initialInputMode {
            resolvedInputMode = explicit
        } else if !target.asset.holdings.isEmpty && target.prefill == nil {
            resolvedInputMode = .quantity
        } else {
            resolvedInputMode = .amount
        }
        _inputMode = State(initialValue: resolvedInputMode)

        var initialEntry = AmountEntry()
        if let prefill = target.prefill {
            for character in prefill {
                initialEntry.append(String(character))
            }
        }
        _entry = State(initialValue: initialEntry)
        #if DEBUG
        if DemoScreen.variant == .amountMoved {
            _mode = State(initialValue: .add)
            _moved = State(initialValue: true)
        }
        #endif

        let initialCategory = QuantityCategory.initial(for: target.asset)
        _quantityCategory = State(initialValue: initialCategory)

        let existingGold = target.asset.holdings.compactMap { holding -> Decimal? in
            if case .gold(let chi) = holding { return chi }
            return nil
        }.first
        let gold = existingGold.map(Quantity.text) ?? ""
        _goldText = State(initialValue: gold)

        let existingCoins = target.asset.holdings.compactMap { holding -> CoinEntryRow? in
            if case .coin(let id, let quantity) = holding {
                return CoinEntryRow(id: id, text: Quantity.text(quantity))
            }
            return nil
        }
        _coinRows = State(initialValue: existingCoins)
        initial = Input(mode: resolvedInputMode, operation: .set, entry: initialEntry,
                        category: initialCategory, gold: gold, coins: existingCoins)
    }

    private var currentAmount: Int64 {
        asset.updatedAt != nil ? asset.amount : 0
    }

    private var computedResult: Int64? {
        guard let typed = entry.value else { return nil }
        return Portfolio.result(current: currentAmount, entry: typed, mode: mode)
    }

    static func difference(from current: Int64, to result: Int64?) -> Int64? {
        guard let result, result != current else { return nil }
        return result - current
    }

    private var amountChange: Int64? {
        guard hasCapital == true, !asset.hasUnpricedHolding else { return nil }
        return Self.difference(from: currentAmount, to: computedResult)
    }

    private func coinChange(_ state: QuantityState) -> CoinChange? {
        guard hasCapital == true, quantityCategory == .crypto, state.canSave else { return nil }
        return CoinChange(from: asset.holdings, to: state.holdings)
    }

    private func checkCapital() throws -> Bool {
        guard asset.role == nil, !asset.usesGoldTrades else { return false }
        let stored = try AssetStore.find(asset.id, in: context)
        guard stored.role == nil, !stored.usesGoldTrades else { return false }
        guard let key = stored.syncKey else { throw AssetError.missing }
        let query = FetchDescriptor<StoredAssetFlow>(predicate: #Predicate { $0.assetKey == key && $0.isOpening })
        let count = try context.fetchCount(query)
        guard count <= 1 else { throw AssetError.save }
        return count == 1
    }

    private var amountValidationError: String? {
        if hasCapital == true && asset.hasUnpricedHolding {
            return "Chưa có giá để tính phần chênh lệch."
        }
        guard let typed = entry.value, computedResult == nil else { return nil }
        return mode == .subtract && typed > currentAmount
            ? "Không thể bớt nhiều hơn số đang có."
            : "Số tiền quá lớn."
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        let quantityState = evaluateQuantity()
        let goldUnitValue: HoldingValue? = (!asset.usesGoldTrades && inputMode == .quantity && quantityCategory == .gold)
            ? (try? priceStore.value(of: [.gold(chi: Decimal(1))], in: context))
            : nil
        let hidesPrefill = amounts.hidden && initial.entry.value != nil && initial.entry == entry
        let change = coinChange(quantityState)
        let canSaveNow = inputMode == .amount
            ? (computedResult != nil && amountValidationError == nil)
            : quantityState.canSave && (change == nil || payment.isValid)

        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        AmountNoteCard(
                            asset: asset,
                            inputMode: inputMode,
                            mode: mode,
                            typedAmount: hidesPrefill ? nil : entry.value,
                            currentAmount: currentAmount,
                            computedResult: computedResult,
                            amountValidationError: amountValidationError,
                            quantityState: quantityState
                        )

                        if asset.role == nil && !asset.usesGoldTrades {
                            Picker("Cách nhập", selection: $inputMode) {
                                ForEach(SheetInputMode.allCases, id: \.self) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .onChange(of: inputMode) { _, _ in
                                focusedField = nil
                            }
                        }

                        if inputMode == .amount {
                            Picker("Chế độ", selection: $mode) {
                                ForEach(EntryMode.allCases, id: \.self) { option in
                                    Text(Self.modeTitle(for: option)).tag(option)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .onChange(of: mode) { _, newMode in
                                entry = AmountEntry()
                                moved = newMode != .set
                            }

                            if let amountChange {
                                differenceRow(amountChange)
                            }

                            if asset.isAutomatic {
                                Text("Số này sẽ được thay khi có thông báo Techcombank mới.")
                                    .font(AppFont.label)
                                    .foregroundStyle(LedgerColors.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            QuantityEntrySection(
                                asset: asset,
                                category: $quantityCategory,
                                goldText: $goldText,
                                coinRows: $coinRows,
                                coinChange: change,
                                payment: $payment,
                                focusedField: $focusedField,
                                goldUnitValue: goldUnitValue,
                                activeGoldKind: quantityState.valued?.goldKind,
                                missingCoinIDs: Set(quantityState.valued?.missingCoins ?? []),
                                showsCryptoNoPrice: !quantityState.holdings.isEmpty && quantityState.valued?.amount == nil,
                                referenceNow: referenceNow,
                                onOpenGoldHistory: { kind in
                                    goldHistoryTarget = GoldHistorySheetTarget(kind: kind)
                                },
                                onAddCoinTapped: {
                                    showingCoinPicker = true
                                },
                                onRetryPrice: {
                                    Task { @MainActor in
                                        await priceStore.refresh(force: true, extraCoinIDs: Set(coinRows.map(\.id)))
                                    }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                #if DEBUG
                .defaultScrollAnchor(DemoScreen.variant == .amountMoved ? .bottom : nil)
                #endif
                .readableColumn()
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)

                if !asset.usesGoldTrades {
                    VStack(spacing: 12) {
                        if inputMode == .amount {
                            AmountKeypad(
                                onKey: { key in entry.append(key) },
                                onDelete: { entry.deleteLast() }
                            )
                            .disabled(hidesPrefill)
                        }

                        saveButton(canSave: hasCapital != nil && canSaveNow && !hidesPrefill,
                                   quantityState: quantityState)
                    }
                    .frame(maxWidth: ReadableColumn.maxWidth)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                }
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(asset.usesGoldTrades ? asset.name : (inputMode == .amount ? "Cập nhật số tiền" : "Cập nhật số lượng"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: GoldTradesRoute.self) { route in
                GoldTradesView(autoOpenNewForm: route.autoOpenForm)
                    .environment(\.bottomBarRoom, 0)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { amounts.button }
                ToolbarItem(placement: .cancellationAction) {
                    Button(asset.usesGoldTrades ? "Xong" : "Hủy") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            renameText = asset.name
                            showingRenameAlert = true
                        } label: {
                            Label("Đổi tên", systemImage: "pencil")
                        }

                        if !asset.isAutomatic && !asset.usesGoldTrades {
                            Button(role: .destructive) {
                                showingDeleteConfirm = true
                            } label: {
                                Label("Xóa thẻ", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Tùy chọn thẻ")
                    .confirmationDialog(
                        "Xóa \u{201C}\(asset.name)\u{201D}?",
                        isPresented: $showingDeleteConfirm,
                        titleVisibility: .visible
                    ) {
                        Button("Xóa thẻ", role: .destructive) {
                            handleDelete()
                        }
                        Button("Hủy", role: .cancel) {}
                    } message: {
                        Text(deletionMessage)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Xong") {
                        focusedField = nil
                    }
                }
            }
            .alert("Đổi tên thẻ", isPresented: $showingRenameAlert) {
                TextField("Tên thẻ", text: $renameText)
                Button("Đổi tên") {
                    handleRename()
                }
                Button("Hủy", role: .cancel) {}
            }
            .sheet(isPresented: $showingCoinPicker) {
                CoinPickerSheet(
                    existingIDs: Set(coinRows.map(\.id))
                ) { coin in
                    if !coinRows.contains(where: { $0.id == coin.id }) {
                        coinRows.append(CoinEntryRow(id: coin.id, text: ""))
                    }
                }
            }
            .sheet(item: $goldHistoryTarget) { target in
                GoldPriceHistorySheet(initialKind: target.kind)
            }
        }
        .alert("Lỗi dữ liệu", isPresented: hasError) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onChange(of: latest) { _, updated in
            if let updated {
                let changedGoldMode = updated.usesGoldTrades != asset.usesGoldTrades
                asset = updated
                if updated.usesGoldTrades {
                    inputMode = .quantity
                    quantityCategory = .gold
                }
                if changedGoldMode {
                    let existingGold = updated.holdings.compactMap { holding -> Decimal? in
                        if case .gold(let chi) = holding { return chi }
                        return nil
                    }.first
                    goldText = existingGold.map { Quantity.text($0) } ?? ""
                }
            }
        }
        .onLedgerRefresh {
            referenceNow = Date()
            do {
                hasCapital = try checkCapital()
            } catch {
                hasCapital = nil
                presentError(error.localizedDescription)
            }
        }
        .task {
            if !asset.isAutomatic { await priceStore.refresh(force: false) }
        }
        .interactiveDismissDisabled(edited)
        .environment(amounts)
        .holdsSync()
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }

    private func differenceRow(_ change: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Phần chênh lệch").font(AppFont.rowTitle)
            Picker("Phần chênh lệch", selection: $moved) {
                Text(change > 0 ? "Tiền nạp thêm" : "Tiền rút ra").tag(true)
                Text("Lời lỗ").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(minHeight: 44)
        }
    }

    private var deletionMessage: String {
        let base = SheetSync.shared.status != .disconnected
            ? "Thẻ này sẽ bị xóa khỏi máy này và cập nhật trong Google Sheet."
            : "Số tiền của thẻ này sẽ bị xóa khỏi máy này."
        return asset.role == .cash ? base + " Thông báo MoMo sẽ không còn cập nhật thẻ nào." : base
    }

    private func balanceChanged(_ card: AssetSnapshot) -> Bool {
        mode == .set && (opening.amount != card.amount || opening.updatedAt != card.updatedAt)
    }

    private func replacementMessage(_ card: AssetSnapshot) -> String {
        var message = card.holdings.isEmpty ? "" :
            "Số lượng đã nhập và giá tự động sẽ bị xóa. Thẻ chỉ giữ số tiền bạn nhập."
        if balanceChanged(card) {
            let balance = amounts.hidden ? LedgerFormat.maskedAmountSpoken : amounts.amount(card.amount)
            message += " Số dư hiện tại là \(balance). Lưu sẽ thay số dư này."
        }
        return message
    }

    private func saveButton(canSave: Bool, quantityState: QuantityState) -> some View {
        Button {
            if inputMode == .amount {
                handleSaveAmount()
            } else {
                handleSaveHoldings(quantityState)
            }
        } label: {
            Text("Lưu")
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.onAccent)
                .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52)
                .background(
                    canSave ? LedgerColors.action : LedgerColors.action.opacity(0.4),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
        }
        .buttonStyle(TactilePressStyle(pressedScale: 0.98, pressedOpacity: 0.9))
        .disabled(!canSave)
        .confirmationDialog(
            pendingReplacement?.holdings.isEmpty == false ? "Xóa số lượng đã nhập?" : "Số dư đã thay đổi",
            isPresented: Binding(get: { pendingReplacement != nil }, set: { if !$0 { pendingReplacement = nil } }),
            titleVisibility: .visible, presenting: pendingReplacement
        ) { card in
            if balanceChanged(card) && amounts.hidden {
                Button("Hiện số để kiểm tra") { amounts.reveal() }
            } else {
                Button("Vẫn lưu", role: .destructive) { handleSaveAmount(confirming: card) }
            }
            Button("Hủy", role: .cancel) {}
        } message: { card in
            Text(replacementMessage(card))
        }
    }

    private func evaluateQuantity() -> QuantityState {
        if asset.usesGoldTrades {
            return QuantityState(holdings: asset.holdings, valued: nil, validationError: nil,
                                 hasIncompleteCoinRow: false, canSave: false)
        }
        switch quantityCategory {
        case .gold:
            let trimmed = goldText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return QuantityState(
                    holdings: [],
                    valued: nil,
                    validationError: nil,
                    hasIncompleteCoinRow: false,
                    canSave: !asset.holdings.isEmpty
                )
            }
            guard let chi = Quantity.parse(trimmed) else {
                return QuantityState(
                    holdings: [],
                    valued: nil,
                    validationError: QuantityEntrySection.invalidQuantity,
                    hasIncompleteCoinRow: false,
                    canSave: false
                )
            }
            guard chi > 0 else {
                return QuantityState(
                    holdings: [],
                    valued: nil,
                    validationError: "Nhập số lượng lớn hơn 0.",
                    hasIncompleteCoinRow: false,
                    canSave: false
                )
            }
            let holdings: [Holding] = [.gold(chi: chi)]
            let valued = try? priceStore.value(of: holdings, in: context)
            return QuantityState(
                holdings: holdings,
                valued: valued,
                validationError: nil,
                hasIncompleteCoinRow: false,
                canSave: true
            )

        case .crypto:
            if coinRows.isEmpty {
                return QuantityState(
                    holdings: [],
                    valued: nil,
                    validationError: nil,
                    hasIncompleteCoinRow: false,
                    canSave: !asset.holdings.isEmpty
                )
            }
            var parsedHoldings: [Holding] = []
            var hasEmptyRow = false
            var validationError: String?

            for row in coinRows {
                let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    hasEmptyRow = true
                    continue
                }
                guard let quantity = Quantity.parse(trimmed) else {
                    validationError = validationError ?? QuantityEntrySection.invalidQuantity
                    continue
                }
                guard quantity > 0 else {
                    validationError = validationError ?? "Nhập số lượng lớn hơn 0."
                    continue
                }
                parsedHoldings.append(.coin(id: row.id, quantity: quantity))
            }

            let valued = parsedHoldings.isEmpty
                ? nil
                : (try? priceStore.value(of: parsedHoldings, in: context))
            let canSave = validationError == nil && !hasEmptyRow && !parsedHoldings.isEmpty
            return QuantityState(
                holdings: parsedHoldings,
                valued: valued,
                validationError: validationError,
                hasIncompleteCoinRow: hasEmptyRow,
                canSave: canSave
            )
        }
    }

    @MainActor
    private func handleSaveAmount(confirming confirmed: AssetSnapshot? = nil) {
        guard let typed = entry.value, computedResult != nil else { return }
        do {
            guard let current = try AssetStore.load(in: context).first(where: { $0.id == asset.id }) else {
                throw AssetError.missing
            }
            asset = current
            if let confirmed {
                guard current == confirmed else {
                    presentError("Thẻ vừa thay đổi. Hãy kiểm tra lại trước khi lưu.")
                    return
                }
            } else if !current.holdings.isEmpty || balanceChanged(current) {
                pendingReplacement = current
                return
            }
            guard try checkCapital() == hasCapital, amountValidationError == nil else {
                presentError("Thẻ vừa thay đổi. Hãy kiểm tra lại trước khi lưu.")
                return
            }
            let result = Portfolio.result(current: current.amount, entry: typed, mode: mode)
            let movement = hasCapital == true && moved ? Self.difference(from: current.amount, to: result) : nil
            try onSave(asset.id, typed, mode, movement)
            dismiss()
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func handleSaveHoldings(_ state: QuantityState) {
        guard state.canSave else { return }
        focusedField = nil
        do {
            guard try checkCapital() == hasCapital else {
                presentError("Thẻ vừa thay đổi. Hãy kiểm tra lại trước khi lưu.")
                return
            }
            let change = coinChange(state)
            if hasCapital == true {
                let stored = try AssetStore.find(asset.id, in: context)
                guard try stored.holdings() == opening.holdings else {
                    presentError("Số lượng vừa thay đổi. Hãy mở lại thẻ.")
                    return
                }
                if change != nil && !payment.isValid { throw AssetError.invalidAmount }
            }
            try onSaveHoldings(asset.id, state.holdings, payment.moneyMoved(for: change))
            dismiss()
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func handleRename() {
        let candidate = renameText
        do {
            asset = try onRename(asset.id, candidate)
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func handleDelete() {
        do {
            try onDelete(asset.id)
            dismiss()
        } catch {
            presentError(error.localizedDescription)
        }
    }

    @MainActor
    private func presentError(_ message: String) {
        Task { @MainActor in
            errorMessage = message
        }
    }

    private static func modeTitle(for mode: EntryMode) -> String {
        switch mode {
        case .set: return "Đặt số mới"
        case .add: return "Thêm"
        case .subtract: return "Bớt"
        }
    }
}

private struct QuantityState {
    let holdings: [Holding]
    let valued: HoldingValue?
    let validationError: String?
    let hasIncompleteCoinRow: Bool
    let canSave: Bool
}

private struct AmountNoteCard: View {
    @Environment(SheetAmounts.self) private var amounts
    let asset: AssetSnapshot
    let inputMode: SheetInputMode
    let mode: EntryMode
    let typedAmount: Int64?
    let currentAmount: Int64
    let computedResult: Int64?
    let amountValidationError: String?
    let quantityState: QuantityState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: asset.name)
                .font(AppFont.strong)
                .foregroundStyle(LedgerColors.onNote)
                .fixedSize(horizontal: false, vertical: true)

            amountDisplay
                .padding(.top, 22)

            footerDisplay
                .padding(.top, 6)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .topLeading)
        .background(LedgerColors.note(asset.colorIndex))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var amountDisplay: some View {
        if asset.hasUnpricedHolding && inputMode == .amount && typedAmount == nil && amountValidationError != nil {
            Text("Chưa có giá")
                .font(AppFont.hero)
                .foregroundStyle(LedgerColors.onNote.opacity(0.92))
        } else if asset.usesGoldTrades {
            if asset.updatedAt != nil {
                AmountText(value: amounts.amount(asset.amount), smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote)
            } else {
                Text("Chưa có giá")
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if inputMode == .amount {
            if let typedAmount {
                AmountText(value: LedgerFormat.entryAmount(typedAmount, mode: mode), smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote)
            } else {
                AmountText(value: amounts.amount(currentAmount), smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote.opacity(0.72))
            }
        } else {
            if quantityState.validationError != nil || quantityState.holdings.isEmpty {
                AmountText(value: amounts.amount(currentAmount), smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote.opacity(0.72))
            } else if let liveAmount = quantityState.valued?.amount {
                AmountText(value: amounts.amount(liveAmount), smallerCurrency: true)
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote)
            } else {
                Text("Chưa có giá")
                    .font(AppFont.hero)
                    .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var footerDisplay: some View {
        if asset.usesGoldTrades {
            Text("Đang tính theo Sổ vàng")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
        } else if inputMode == .amount {
            if let amountValidationError {
                errorFooter(amountValidationError)
            } else if let computedResult, mode != .set {
                let resultText = "Sau khi lưu: \(amounts.amount(computedResult))"
                Text(verbatim: resultText)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(resultText))
            } else {
                previousAmountFooter
            }
        } else {
            if let validationError = quantityState.validationError {
                errorFooter(validationError)
            } else if !quantityState.holdings.isEmpty && quantityState.valued?.amount == nil {
                Text("Chưa có giá. Hãy kiểm tra mạng rồi thử lại.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            } else if quantityState.hasIncompleteCoinRow {
                Text("Nhập số lượng cho tất cả các đồng.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            } else if quantityState.holdings.isEmpty && !asset.holdings.isEmpty {
                Text("Lưu để quay về nhập số tiền thủ công.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.onNote.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                previousAmountFooter
            }
        }
    }

    private func errorFooter(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .symbolVariant(.none)
                .accessibilityHidden(true)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(AppFont.label)
        .foregroundStyle(LedgerColors.onNote)
    }

    private var previousAmountFooter: some View {
        let text = asset.updatedAt != nil
            ? "Trước đó \(amounts.amount(asset.amount))"
            : "Chưa nhập"
        return Text(verbatim: text)
            .font(AppFont.label)
            .monospacedDigit()
            .foregroundStyle(LedgerColors.onNote.opacity(0.92))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(LedgerFormat.spoken(text))
    }
}
