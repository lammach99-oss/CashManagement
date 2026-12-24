import CashCore
import SwiftData
import SwiftUI

struct GoldTradeFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let target: GoldTradeFormTarget
    let hasExistingTrades: Bool
    let typedCardChi: Decimal?
    let onSaved: @MainActor () -> Void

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

    init(
        target: GoldTradeFormTarget,
        hasExistingTrades: Bool,
        typedCardChi: Decimal?,
        onSaved: @escaping @MainActor () -> Void
    ) {
        self.target = target
        self.hasExistingTrades = hasExistingTrades
        self.typedCardChi = typedCardChi
        self.onSaved = onSaved
    }

    private enum FormField: Hashable {
        case chi
        case price
        case note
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

    private var parsedPrice: Int64? {
        Self.parsePrice(priceText)
    }

    private var liveTotal: Int64? {
        guard let chi = parsedChi, let price = parsedPrice else { return nil }
        return try? GoldTrades.roundedTotal(chi: chi, pricePerChi: price)
    }

    private var canSave: Bool {
        parsedChi != nil && parsedPrice != nil
    }

    private var showsFirstTradeBanner: Bool {
        editingTrade == nil && !hasExistingTrades && typedCardChi != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if showsFirstTradeBanner, let typedCardChi {
                            firstTradeBanner(typedChi: typedCardChi)
                        }

                        WalletSegmentedControl(
                            options: [true, false],
                            selection: isBuy,
                            title: { $0 ? "Mua" : "Bán" }
                        ) { newIsBuy in
                            guard newIsBuy != isBuy else { return }
                            isBuy = newIsBuy
                            storeError = nil
                            updateSuggestedPrice(replaceFieldIfSuggested: true)
                        }

                        WalletSegmentedControl(
                            options: GoldKind.allCases,
                            selection: kind,
                            title: LedgerFormat.goldKindName
                        ) { newKind in
                            guard newKind != kind else { return }
                            kind = newKind
                            storeError = nil
                            updateSuggestedPrice(replaceFieldIfSuggested: true)
                        }

                        quantityAndPriceCard

                        if let storeError {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .accessibilityHidden(true)
                                Text(verbatim: storeError)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(AppFont.labelMedium)
                            .foregroundStyle(LedgerColors.moneyOut)
                            .padding(.horizontal, 4)
                        }

                        totalCard

                        dateAndNoteCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 16)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)

                saveButton
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
            }
            .background(LedgerColors.canvas.ignoresSafeArea())
            .navigationTitle(editingTrade == nil ? "Thêm giao dịch vàng" : "Sửa giao dịch vàng")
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
                        focusedField = nil
                    }
                }
            }
        }
        .onAppear {
            loadInitialState()
        }
        .presentationDetents([.large])
    }

    private func firstTradeBanner(typedChi: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.accent)
                    .accessibilityHidden(true)

                Text("Sau khi lưu, số chỉ trên thẻ Vàng sẽ lấy từ sổ này. Hãy nhập cả số vàng đang có.")
                    .font(AppFont.label)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                chiText = Quantity.text(typedChi)
                storeError = nil
            } label: {
                Text(verbatim: "Điền sẵn \(Quantity.text(typedChi)) chỉ")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(LedgerColors.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        LedgerColors.accent.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.97, pressedOpacity: 0.88))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var quantityAndPriceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                chiInputRow
                Text("1 lượng = 10 chỉ")
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                priceInputRow

                if priceIsSuggested, suggestedPrice != nil {
                    Text(isBuy
                         ? "Đang điền theo giá tiệm bán ra gần nhất."
                         : "Đang điền theo giá tiệm mua vào gần nhất.")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let suggestedPrice, parsedPrice != suggestedPrice {
                    Button {
                        priceText = LedgerFormat.plainAmount(suggestedPrice)
                        priceIsSuggested = true
                        storeError = nil
                    } label: {
                        Text(verbatim: "Dùng giá tiệm (\(LedgerFormat.unsignedAmount(suggestedPrice)))")
                            .font(AppFont.labelStrong)
                            .foregroundStyle(LedgerColors.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    @ViewBuilder
    private var chiInputRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text("Số chỉ")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                chiTextField(alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Số chỉ")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                chiTextField(alignment: .trailing)
                    .frame(maxWidth: 160)
            }
        }
    }

    private func chiTextField(alignment: TextAlignment) -> some View {
        TextField("0", text: $chiText)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.heading)
            .monospacedDigit()
            .focused($focusedField, equals: .chi)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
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
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                priceTextField(alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Giá mỗi chỉ")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                priceTextField(alignment: .trailing)
                    .frame(maxWidth: 180)
            }
        }
    }

    private func priceTextField(alignment: TextAlignment) -> some View {
        TextField("0", text: $priceText)
            .keyboardType(.numberPad)
            .multilineTextAlignment(alignment)
            .font(AppFont.strong)
            .monospacedDigit()
            .focused($focusedField, equals: .price)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                LedgerColors.canvas,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .accessibilityLabel("Giá mỗi chỉ")
            .onChange(of: priceText) { _, newValue in
                let formatted = Self.formatPriceText(newValue)
                if formatted != newValue {
                    priceText = formatted
                }
                storeError = nil
                if let suggested = suggestedPrice, Self.parsePrice(formatted) == suggested {
                    return
                }
                priceIsSuggested = false
            }
    }

    private var totalCard: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Thành tiền")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                    AmountText(value: liveTotal.map(LedgerFormat.unsignedAmount) ?? "\u{2013}")
                        .font(AppFont.subtotal)
                        .foregroundStyle(liveTotal == nil ? .secondary : .primary)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Thành tiền")
                        .font(AppFont.strong)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    AmountText(value: liveTotal.map(LedgerFormat.unsignedAmount) ?? "\u{2013}")
                        .font(AppFont.subtotal)
                        .foregroundStyle(liveTotal == nil ? .secondary : .primary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private var dateAndNoteCard: some View {
        let upperBound = max(maxDate, date)
        return VStack(alignment: .leading, spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ngày")
                        .font(AppFont.strong)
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
                        .font(AppFont.strong)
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

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Ghi chú")
                    .font(AppFont.labelStrong)
                    .foregroundStyle(.secondary)
                TextField("Ví dụ: Vàng đã có, tiệm mua…", text: $note)
                    .font(AppFont.body)
                    .focused($focusedField, equals: .note)
                    .submitLabel(.done)
                    .onSubmit {
                        focusedField = nil
                    }
            }
        }
        .padding(16)
        .background(
            LedgerColors.surface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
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
                .frame(maxWidth: .infinity, minHeight: 54, maxHeight: 54)
                .background(
                    canSave ? LedgerColors.action : LedgerColors.action.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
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
    }

    @MainActor
    private func updateSuggestedPrice(replaceFieldIfSuggested: Bool) {
        let fetched = (try? GoldTradeStore.suggestedPrice(isBuy: isBuy, kind: kind, in: context)) ?? nil
        suggestedPrice = fetched
        if replaceFieldIfSuggested && priceIsSuggested {
            if let fetched {
                priceText = LedgerFormat.plainAmount(fetched)
                priceIsSuggested = true
            } else {
                priceText = ""
                priceIsSuggested = false
            }
        }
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
            try GoldTradeStore.save(draft, editing: editingTrade?.id, in: context)
            onSaved()
            dismiss()
        } catch {
            storeError = error.localizedDescription
        }
    }

    private static func formatPriceText(_ raw: String) -> String {
        let digits = raw.filter { $0 >= "0" && $0 <= "9" }
        guard !digits.isEmpty else { return "" }
        let capped = String(digits.prefix(12))
        guard let value = Int64(capped) else { return capped }
        return LedgerFormat.plainAmount(value)
    }

    private static func parsePrice(_ text: String) -> Int64? {
        var digits = ""
        for scalar in text.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                digits.unicodeScalars.append(scalar)
            } else if scalar == "." || scalar == "," || scalar == " " || scalar == "\u{00A0}" || scalar == "₫" {
                continue
            } else {
                return nil
            }
        }
        guard !digits.isEmpty, let value = Int64(digits), value > 0 else { return nil }
        return value
    }
}
