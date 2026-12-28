import CashCore
import SwiftData
import SwiftUI

struct GoldTradeFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let target: GoldTradeFormTarget
    @State private var amounts = SheetAmounts()
    @State private var firstCard: AssetSnapshot?
    @State private var initial: Input?

    private struct Input: Equatable {
        let buy: Bool
        let kind: GoldKind
        let chi: String
        let price: String
        let date: Date
        let note: String
    }

    private var input: Input {
        Input(buy: isBuy, kind: kind, chi: chiText, price: parsedPrice.map { String($0) } ?? priceText,
              date: date, note: note)
    }

    @State private var isBuy = true
    @State private var kind: GoldKind = .sjc
    @State private var chiText = ""
    @State private var priceText = ""
    @State private var date = Date()
    @State private var maxDate = Date()
    @State private var note = ""
    @State private var suggestedPrice: Int64? = nil
    @State private var priceIsSuggested = false
    @State private var storeError: String? = nil
    @State private var didLoad = false
    @FocusState private var focusedField: FormField?

    // WalletCardDetail can open this form from a different card than the one the book will use.
    init(target: GoldTradeFormTarget, hasExistingTrades _: Bool = false, typedCardChi _: Decimal? = nil) {
        self.target = target
    }

    private enum FormField: Hashable {
        case chi
        case price
        case note
    }

    private enum PriceValidation: Equatable {
        case empty
        case valid(Int64)
        case notPositive
        case tooLarge
        case invalidFormat

        var value: Int64? {
            if case .valid(let amount) = self { return amount }
            return nil
        }

        var errorMessage: String? {
            switch self {
            case .empty, .valid:
                return nil
            case .notPositive:
                return "Đơn giá phải lớn hơn 0."
            case .tooLarge:
                return "Đơn giá tối đa \(LedgerFormat.unsignedAmount(Portfolio.maximumAmount))."
            case .invalidFormat:
                return "Đơn giá không hợp lệ. Chỉ nhập chữ số hoặc nhóm hàng nghìn bằng dấu chấm, dấu phẩy hoặc dấu cách."
            }
        }
    }

    private var editingTrade: GoldTrade? {
        if case .edit(let trade) = target.mode {
            return trade
        }
        return nil
    }

    private var parsedChi: Decimal? {
        let trimmed = chiText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return Quantity.parse(trimmed)
    }

    private var priceValidation: PriceValidation {
        Self.validatePrice(priceText)
    }

    private var parsedPrice: Int64? {
        priceValidation.value
    }

    private var priceError: String? {
        priceValidation.errorMessage
    }

    private var liveTotal: Int64? {
        guard let chi = parsedChi, let price = parsedPrice else { return nil }
        return try? GoldTrades.roundedTotal(chi: chi, pricePerChi: price)
    }

    private var canSave: Bool {
        initial != nil && parsedChi != nil && parsedPrice != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let firstCard, !firstCard.holdings.isEmpty || firstCard.updatedAt != nil {
                            firstTradeBanner(firstCard)
                        }

                        Picker("Loại giao dịch", selection: $isBuy) {
                            Text("Mua").tag(true)
                            Text("Bán").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: isBuy) { _, _ in
                            storeError = nil
                            updateSuggestedPrice(replaceFieldIfSuggested: true)
                        }

                        Picker("Loại vàng", selection: $kind) {
                            ForEach(GoldKind.allCases, id: \.self) { item in
                                Text(LedgerFormat.goldKindName(item)).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: kind) { _, _ in
                            storeError = nil
                            updateSuggestedPrice(replaceFieldIfSuggested: true)
                        }

                        quantityAndPriceSection

                        if let storeError {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "exclamationmark.circle")
                                    .symbolVariant(.none)
                                    .accessibilityHidden(true)
                                Text(verbatim: storeError)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(AppFont.labelMedium)
                            .foregroundStyle(LedgerColors.moneyOut)
                        }

                        totalRow

                        dateAndNoteSection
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
            .navigationTitle(editingTrade == nil ? "Thêm giao dịch vàng" : "Sửa giao dịch vàng")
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
        }
        .onAppear {
            loadInitialState()
        }
        .interactiveDismissDisabled(initial != nil && initial != input)
        .holdsSync()
        .presentationDetents([.large])
    }

    private func firstTradeBanner(_ card: AssetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Khi lưu, thẻ “\(card.name)” sẽ lấy giá trị từ Sổ vàng thay cho số đã nhập. Hãy nhập cả số vàng đang có.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if case .gold(let chi)? = card.holdings.first {
                let value = amounts.hidden ? LedgerFormat.maskedAmount : Quantity.text(chi)
                Button("Điền sẵn \(value) chỉ") {
                    chiText = Quantity.text(chi)
                    storeError = nil
                }
                .font(AppFont.labelStrong)
                .frame(minHeight: 44)
                .accessibilityLabel(LedgerFormat.spoken("Điền sẵn \(value) chỉ"))
                .disabled(amounts.hidden)
            }
            Divider()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var quantityAndPriceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                chiInputRow
                if !chiText.isEmpty && parsedChi == nil {
                    Text(QuantityEntrySection.invalidQuantity)
                        .font(AppFont.labelMedium)
                        .foregroundStyle(LedgerColors.moneyOut)
                }
                Text("1 lượng = 10 chỉ")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
            }

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 6) {
                priceInputRow

                if let priceError {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                            .symbolVariant(.none)
                            .accessibilityHidden(true)
                        Text(verbatim: priceError)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(AppFont.labelMedium)
                    .foregroundStyle(LedgerColors.moneyOut)
                }

                if priceIsSuggested, suggestedPrice != nil, priceError == nil {
                    Text(isBuy
                         ? "Đang điền theo giá tiệm bán ra gần nhất."
                         : "Đang điền theo giá tiệm mua vào gần nhất.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let suggestedPrice, parsedPrice != suggestedPrice {
                    Button {
                        priceText = formattedPriceForFocusState(suggestedPrice)
                        priceIsSuggested = true
                        storeError = nil
                    } label: {
                        let label = "Dùng giá tiệm (\(amounts.amount(suggestedPrice)))"
                        Text(verbatim: label)
                            .accessibilityLabel(LedgerFormat.spoken(label))
                            .font(AppFont.labelStrong)
                            .foregroundStyle(.primary)
                            .frame(minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .disabled(amounts.hidden)
                }
            }

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)
        }
    }

    @ViewBuilder
    private var chiInputRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text("Số chỉ")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                chiTextField(alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Số chỉ")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                chiTextField(alignment: .trailing)
                    .frame(maxWidth: 180)
            }
        }
    }

    @ViewBuilder
    private func chiTextField(alignment: TextAlignment) -> some View {
        if amounts.hidden && editingTrade != nil {
            amounts.maskedField("Số chỉ", alignment: alignment)
        } else {
            chiEditor(alignment: alignment)
        }
    }

    private func chiEditor(alignment: TextAlignment) -> some View {
        TextField("0", text: $chiText)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.heading)
            .monospacedDigit()
            .focused($focusedField, equals: .chi)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .accessibilityLabel("Số chỉ")
            .onChange(of: chiText) { _, _ in
                storeError = nil
            }
    }

    @ViewBuilder
    private var priceInputRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text("Giá mỗi chỉ")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                priceTextField(alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Giá mỗi chỉ")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                priceTextField(alignment: .trailing)
                    .frame(maxWidth: 180)
            }
        }
    }

    @ViewBuilder
    private func priceTextField(alignment: TextAlignment) -> some View {
        if amounts.hidden && (editingTrade != nil || priceIsSuggested) {
            amounts.maskedField("Giá mỗi chỉ", alignment: alignment)
        } else {
            priceEditor(alignment: alignment)
        }
    }

    private func priceEditor(alignment: TextAlignment) -> some View {
        TextField("0", text: $priceText)
            .keyboardType(.numberPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: .price)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.controlFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .accessibilityLabel("Giá mỗi chỉ")
            .onChange(of: priceText) { _, newValue in
                let validation = Self.validatePrice(newValue)
                if focusedField == .price,
                   case .valid(let value) = validation,
                   !Self.isPlainASCIIDigits(newValue) {
                    let plain = String(value)
                    if priceText != plain {
                        priceText = plain
                    }
                }
                storeError = nil
                if let suggested = suggestedPrice, validation.value == suggested {
                    return
                }
                priceIsSuggested = false
            }
            .onChange(of: focusedField) { oldValue, newValue in
                if newValue == .price {
                    if case .valid(let value) = Self.validatePrice(priceText),
                       !Self.isPlainASCIIDigits(priceText) {
                        priceText = String(value)
                    }
                } else if oldValue == .price {
                    if case .valid(let value) = Self.validatePrice(priceText) {
                        let grouped = LedgerFormat.plainAmount(value)
                        if priceText != grouped {
                            priceText = grouped
                        }
                    }
                }
            }
    }

    private var totalRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Thành tiền")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                        AmountText(value: liveTotal.map(amounts.amount) ?? "\u{2013}")
                            .font(AppFont.subtotal)
                            .foregroundStyle(liveTotal == nil ? LedgerColors.secondaryText : .primary)
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("Thành tiền")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(LedgerColors.secondaryText)
                        Spacer(minLength: 8)
                        AmountText(value: liveTotal.map(amounts.amount) ?? "\u{2013}")
                            .font(AppFont.subtotal)
                            .foregroundStyle(liveTotal == nil ? LedgerColors.secondaryText : .primary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)
        }
    }

    private var masksNote: Bool { initial?.note == note && amounts.note(note) != note }

    private var noteBinding: Binding<String> {
        Binding(get: { masksNote ? amounts.note(note) : note }, set: { if !masksNote { note = $0 } })
    }

    private var dateAndNoteSection: some View {
        let upperBound = max(maxDate, date)
        return VStack(alignment: .leading, spacing: 14) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ngày")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                    DatePicker(
                        "Ngày",
                        selection: $date,
                        in: ...upperBound,
                        displayedComponents: .date
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                }
            } else {
                HStack(spacing: 12) {
                    Text("Ngày")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    DatePicker(
                        "Ngày",
                        selection: $date,
                        in: ...upperBound,
                        displayedComponents: .date
                    )
                    .datePickerStyle(.compact)
                    .labelsHidden()
                }
            }

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)

            VStack(alignment: .leading, spacing: 6) {
                Text("Ghi chú")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                TextField("Ví dụ: Vàng đã có, tiệm mua…", text: noteBinding)
                    .disabled(masksNote)
                    .font(AppFont.body)
                    .focused($focusedField, equals: .note)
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
        }
        .environment(\.calendar, Prices.calendar)
        .environment(\.timeZone, Prices.calendar.timeZone)
        .onChange(of: date) { _, _ in
            storeError = nil
        }
    }

    private var saveButton: some View {
        Button {
            handleSave()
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
    }

    @MainActor
    private func loadInitialState() {
        guard !didLoad else { return }
        didLoad = true
        maxDate = Date()

        switch target.mode {
        case .new:
            do {
                firstCard = try GoldTradeStore.firstLinkTarget(in: context)
                let draft = try GoldTradeStore.newDraft(in: context)
                isBuy = draft.isBuy
                kind = draft.kind
                chiText = draft.chi.map(Quantity.text) ?? ""
                date = min(draft.date, maxDate)
                note = draft.note
                suggestedPrice = draft.pricePerChi
                if let price = draft.pricePerChi {
                    priceText = LedgerFormat.plainAmount(price)
                    priceIsSuggested = true
                } else {
                    priceText = ""
                    priceIsSuggested = false
                }
            } catch {
                storeError = error.localizedDescription
                return
            }

        case .edit(let trade):
            isBuy = trade.isBuy
            kind = trade.kind
            chiText = Quantity.text(trade.chi)
            priceText = LedgerFormat.plainAmount(trade.pricePerChi)
            date = trade.date
            note = trade.note
            priceIsSuggested = false
            updateSuggestedPrice(replaceFieldIfSuggested: false)
        }
        initial = input
    }

    @MainActor
    private func updateSuggestedPrice(replaceFieldIfSuggested: Bool) {
        let fetched = (try? GoldTradeStore.suggestedPrice(isBuy: isBuy, kind: kind, in: context)) ?? nil
        suggestedPrice = fetched
        if replaceFieldIfSuggested && priceIsSuggested {
            if let fetched {
                priceText = formattedPriceForFocusState(fetched)
                priceIsSuggested = true
            } else {
                priceText = ""
                priceIsSuggested = false
            }
        }
    }

    private func formattedPriceForFocusState(_ amount: Int64) -> String {
        focusedField == .price ? String(amount) : LedgerFormat.plainAmount(amount)
    }

    @MainActor
    private func handleSave() {
        focusedField = nil
        let draft = GoldTradeDraft(
            isBuy: isBuy,
            kind: kind,
            chi: parsedChi,
            pricePerChi: parsedPrice,
            date: date,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            if editingTrade == nil, try GoldTradeStore.firstLinkTarget(in: context) != firstCard {
                storeError = "Thẻ vàng đã thay đổi. Hãy mở lại để kiểm tra trước khi lưu."
                return
            }
            try GoldTradeStore.save(draft, editing: editingTrade?.id, in: context)
            dismiss()
        } catch {
            storeError = error.localizedDescription
        }
    }

    private static func isPlainASCIIDigits(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    private static func validatePrice(_ text: String) -> PriceValidation {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        let digits: String
        if isPlainASCIIDigits(trimmed) {
            digits = trimmed
        } else if let groupedDigits = parseGroupedDigits(trimmed) {
            digits = groupedDigits
        } else {
            return .invalidFormat
        }

        let stripped = String(digits.drop { $0 == "0" })
        guard !stripped.isEmpty else { return .notPositive }
        guard stripped.count <= 12,
              let value = Int64(stripped),
              value <= Portfolio.maximumAmount else {
            return .tooLarge
        }
        return .valid(value)
    }

    private static func parseGroupedDigits(_ text: String) -> String? {
        var separator: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                continue
            }
            let normalizedSep: Unicode.Scalar
            if scalar == "." || scalar == "," {
                normalizedSep = scalar
            } else if scalar == " " || scalar == "\u{00A0}" {
                normalizedSep = " "
            } else {
                return nil
            }
            if let existing = separator, existing != normalizedSep {
                return nil
            }
            separator = normalizedSep
        }
        guard let separator else { return nil }

        var groups: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            let isSep = (separator == " ")
                ? (scalar == " " || scalar == "\u{00A0}")
                : (scalar == separator)
            if isSep {
                groups.append(current)
                current = ""
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        groups.append(current)

        guard groups.count >= 2,
              let first = groups.first,
              (1...3).contains(first.count),
              first.first != "0" else {
            return nil
        }
        for group in groups.dropFirst() {
            guard group.count == 3 else { return nil }
        }
        return groups.joined()
    }
}
