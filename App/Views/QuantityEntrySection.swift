import CashCore
import SwiftData
import SwiftUI

enum SheetInputMode: Hashable, CaseIterable {
    case amount
    case quantity

    var title: String {
        switch self {
        case .amount: return "Số tiền"
        case .quantity: return "Số lượng"
        }
    }
}

enum QuantityCategory: Hashable, CaseIterable {
    case gold
    case crypto

    var title: String {
        switch self {
        case .gold: return "Vàng"
        case .crypto: return "Crypto"
        }
    }

    static func initial(for asset: AssetSnapshot) -> QuantityCategory {
        if let first = asset.holdings.first {
            switch first {
            case .gold: return .gold
            case .coin: return .crypto
            }
        }
        let normalized = LedgerFormat.normalizeForSearch(asset.name)
        if normalized.contains("crypto") || normalized.contains("coin") {
            return .crypto
        }
        if asset.name.localizedCaseInsensitiveContains("vàng") || normalized.contains("vang") {
            return .gold
        }
        return .gold
    }
}

struct CoinEntryRow: Identifiable, Equatable {
    let id: String
    var text: String
}

enum QuantityFieldFocus: Hashable {
    case gold
    case coin(String)
    case moneyMoved
}

enum CoinChange {
    case increase, decrease, mixed

    init?(from old: [Holding], to new: [Holding]) {
        var quantities = [String: Decimal]()
        for case let .coin(id, quantity) in old { quantities[id] = quantity }
        var up = false
        var down = false
        for case let .coin(id, quantity) in new {
            let previous = quantities.removeValue(forKey: id) ?? 0
            if quantity > previous { up = true }
            if quantity < previous { down = true }
        }
        if !quantities.isEmpty { down = true }
        guard up || down else { return nil }
        self = up && down ? .mixed : up ? .increase : .decrease
    }
}

struct CoinPayment {
    var text = ""
    var paid = true {
        didSet { if oldValue != paid { text = "" } }
    }

    mutating func directionChanged(from old: CoinChange?, to new: CoinChange?) {
        if old != new { text = "" }
    }

    var isValid: Bool { text.isEmpty || Credit.parseAmount(text) != nil }

    func moneyMoved(for change: CoinChange?) -> Int64? {
        guard let change, let value = Credit.parseAmount(text), value > 0 else { return nil }
        switch change {
        case .increase: return value
        case .decrease: return -value
        case .mixed: return paid ? value : -value
        }
    }
}

struct QuantityEntrySection: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let asset: AssetSnapshot
    @Binding var category: QuantityCategory
    @Binding var goldText: String
    @Binding var coinRows: [CoinEntryRow]
    let coinChange: CoinChange?
    @Binding var payment: CoinPayment
    var focusedField: FocusState<QuantityFieldFocus?>.Binding
    let goldUnitValue: HoldingValue?
    let activeGoldKind: GoldKind?
    let missingCoinIDs: Set<String>
    let showsCryptoNoPrice: Bool
    let referenceNow: Date
    let onOpenGoldHistory: (GoldKind) -> Void
    let onAddCoinTapped: () -> Void
    let onRetryPrice: () -> Void

    @Environment(SheetAmounts.self) private var amounts
    static let invalidQuantity = "Dùng dấu phẩy cho phần thập phân, ví dụ 0,125."

    private var priceStore: PriceStore { PriceStore.shared }

    private static let coinsByID: [String: Coin] = Dictionary(
        uniqueKeysWithValues: Coins.all.map { ($0.id, $0) }
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if asset.holdings.isEmpty && !asset.usesGoldTrades {
                Picker("Loại tài sản", selection: $category) {
                    ForEach(QuantityCategory.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: category) { _, _ in
                    focusedField.wrappedValue = nil
                }
            }

            switch category {
            case .gold:
                goldSection
            case .crypto:
                cryptoSection
                if let coinChange { paymentRow(coinChange) }
            }

            footerSection
        }
    }

    @ViewBuilder
    private var goldSection: some View {
        let calendar = LedgerFormat.calendar
        let heldChi: Decimal = asset.holdings.compactMap { holding -> Decimal? in
            if case .gold(let chi) = holding { return chi }
            return nil
        }.first ?? .zero

        VStack(alignment: .leading, spacing: 14) {
            if asset.usesGoldTrades {
                let heldChiText = amounts.hidden ? LedgerFormat.maskedAmount : "\(Quantity.text(heldChi)) chỉ"
                VStack(alignment: .leading, spacing: 6) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Số chỉ")
                                .font(AppFont.rowTitle)
                                .foregroundStyle(.primary)
                            Text(verbatim: heldChiText)
                                .font(AppFont.heading)
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                                .accessibilityLabel(LedgerFormat.spoken(heldChiText))
                        }
                    } else {
                        HStack(spacing: 12) {
                            Text("Số chỉ")
                                .font(AppFont.rowTitle)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(verbatim: heldChiText)
                                .font(AppFont.heading)
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                                .accessibilityLabel(LedgerFormat.spoken(heldChiText))
                        }
                    }

                    Text("Số chỉ được tính tự động từ các giao dịch trong Sổ vàng.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    goldInputRow

                    Text("1 lượng = 10 chỉ")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                if asset.usesGoldTrades {
                    ForEach(asset.goldPositions, id: \.kind) { position in
                        let kind = LedgerFormat.goldKindName(position.kind)
                        let quantity = amounts.hidden ? LedgerFormat.maskedAmount : Quantity.text(position.chi)
                        let price = position.quote.map { "mua vào " + amounts.amount($0.price.buy / 10) + "/chỉ" }
                        let line = "\(kind), \(quantity) chỉ, \(price ?? "chưa có giá")"
                        Text(verbatim: line)
                            .font(AppFont.labelMedium)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(LedgerFormat.spoken(line))
                        if let source = LedgerFormat.goldPriceSource(position, now: referenceNow) {
                            Text(verbatim: source)
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.secondaryText)
                        }
                    }
                } else if let pricePerChi = goldUnitValue?.amount {
                    let kind = activeGoldKind ?? goldUnitValue?.goldKind ?? asset.goldKind ?? .sjc
                    let line = LedgerFormat.goldBuyPerChiLine(kind: kind, pricePerChi: pricePerChi, masked: amounts.hidden)
                    Text(verbatim: line)
                        .accessibilityLabel(LedgerFormat.spoken(line))
                        .font(AppFont.labelMedium)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let priceDate = goldUnitValue?.priceDate {
                        Text(verbatim: "Cập nhật \(LedgerFormat.priceUpdated(priceDate, now: referenceNow, calendar: calendar))")
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    noPriceRow
                }
            }

            VStack(spacing: 0) {
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                NavigationLink(value: GoldTradesRoute()) {
                    HStack(spacing: 12) {
                        Image(systemName: "book.closed")
                            .symbolVariant(.none)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .accessibilityHidden(true)

                        Text("Sổ vàng")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)

                        Image(systemName: "chevron.right")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture().onEnded {
                    focusedField.wrappedValue = nil
                })

                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                Button {
                    focusedField.wrappedValue = nil
                    onOpenGoldHistory(activeGoldKind ?? goldUnitValue?.goldKind ?? asset.goldKind ?? .sjc)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .symbolVariant(.none)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .accessibilityHidden(true)

                        Text("Lịch sử giá vàng")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)

                        Image(systemName: "chevron.right")
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)
            }
        }
    }

    @ViewBuilder
    private var goldInputRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text("Số chỉ")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                goldTextField(alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Số chỉ")
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                goldTextField(alignment: .trailing)
                    .frame(maxWidth: 160)
            }
        }
    }

    @ViewBuilder
    private func goldTextField(alignment: TextAlignment) -> some View {
        if amounts.hidden && !asset.holdings.isEmpty {
            amounts.maskedField("Số chỉ", alignment: alignment)
        } else {
            TextField("0", text: $goldText)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(alignment)
                .font(AppFont.heading)
                .monospacedDigit()
                .focused(focusedField, equals: .gold)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    LedgerColors.controlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .accessibilityLabel("Số chỉ")
        }
    }

    @ViewBuilder
    private var cryptoSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !coinRows.isEmpty {
                ForEach($coinRows) { $row in
                    coinEntryRow($row)
                    Rectangle()
                        .fill(LedgerColors.separator)
                        .frame(height: 0.5)
                }
            }

            Button {
                focusedField.wrappedValue = nil
                onAddCoinTapped()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "plus")
                        .symbolVariant(.none)
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                    Text("Thêm đồng")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.vertical, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(LedgerColors.separator)
                .frame(height: 0.5)

            if showsCryptoNoPrice || !missingCoinIDs.isEmpty {
                noPriceRow
                    .padding(.top, 12)
            }
        }
    }

    private func paymentRow(_ change: CoinChange) -> some View {
        let paid = change == .increase || (change == .mixed && payment.paid)
        let label = paid ? "Tiền đã trả" : "Tiền nhận về"
        return VStack(alignment: .leading, spacing: 6) {
            if coinRows.isEmpty {
                Text("Khi hết coin, thẻ chuyển sang nhập tay. Có tiền nhận về thì thẻ còn 0 ₫, để trống thì giữ giá trị hiện tại.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if change == .mixed {
                Picker("Tiền mua bán", selection: $payment.paid) {
                    Text("Tiền đã trả").tag(true)
                    Text("Tiền nhận về").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
            } else {
                Text(label).font(AppFont.rowTitle)
            }
            if amounts.hidden {
                amounts.maskedField(label, alignment: .leading)
                Button("Hiện số để nhập") { amounts.reveal() }
                    .frame(minHeight: 44)
            } else {
                TextField("Không bắt buộc", text: $payment.text)
                    .keyboardType(.numberPad)
                    .font(AppFont.strong)
                    .monospacedDigit()
                    .focused(focusedField, equals: .moneyMoved)
                    .frame(minHeight: 44)
                    .accessibilityLabel(label)
            }
            Text(payment.isValid ? "Để trống nếu không trả hoặc nhận tiền." : CreditFormat.amountHint(allowZero: true))
                .font(AppFont.label)
                .foregroundStyle(payment.isValid ? LedgerColors.secondaryText : LedgerColors.moneyOut)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func coinEntryRow(_ row: Binding<CoinEntryRow>) -> some View {
        let coinID = row.wrappedValue.id
        let coin = Self.coinsByID[coinID]
        let symbol = coin?.symbol ?? coinID.uppercased()
        let name = coin?.name ?? coinID
        let status = coinRowStatus(for: row.wrappedValue)

        VStack(alignment: .leading, spacing: 8) {
            if dynamicTypeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: symbol)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        Text(verbatim: name)
                            .font(AppFont.label)
                            .foregroundStyle(LedgerColors.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    removeCoinButton(id: coinID, name: name)
                }

                coinTextField(row: row, symbol: symbol, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: symbol)
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(verbatim: name)
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.secondaryText)
                            .lineLimit(1)
                    }
                    .frame(minWidth: 72, alignment: .leading)

                    Spacer(minLength: 4)

                    coinTextField(row: row, symbol: symbol, alignment: .trailing)
                        .frame(maxWidth: 150)

                    removeCoinButton(id: coinID, name: name)
                }
            }

            if let status {
                Text(verbatim: status.text)
                    .font(AppFont.label)
                    .monospacedDigit()
                    .foregroundStyle(status.isError ? LedgerColors.moneyOut : LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(status.text))
            }
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func coinTextField(
        row: Binding<CoinEntryRow>,
        symbol: String,
        alignment: TextAlignment
    ) -> some View {
        let field = QuantityFieldFocus.coin(row.wrappedValue.id)
        if amounts.hidden && asset.holdings.coinIDs.contains(row.wrappedValue.id) {
            amounts.maskedField("Số lượng \(symbol)", alignment: alignment)
        } else {
            TextField("0", text: row.text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(alignment)
                .font(AppFont.strong)
                .monospacedDigit()
                .focused(focusedField, equals: field)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    LedgerColors.controlFill,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .accessibilityLabel("Số lượng \(symbol)")
        }
    }

    private func removeCoinButton(id: String, name: String) -> some View {
        Button {
            if focusedField.wrappedValue == .coin(id) {
                focusedField.wrappedValue = nil
            }
            coinRows.removeAll { $0.id == id }
        } label: {
            Image(systemName: "minus.circle")
                .symbolVariant(.none)
                .font(AppFont.heading)
                .foregroundStyle(LedgerColors.secondaryText)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Xóa \(name)")
    }

    private func coinRowStatus(for row: CoinEntryRow) -> (text: String, isError: Bool)? {
        let trimmed = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let quantity = Quantity.parse(trimmed) else {
            return (Self.invalidQuantity, true)
        }
        guard quantity > 0 else {
            return ("Nhập số lượng lớn hơn 0.", true)
        }
        if missingCoinIDs.contains(row.id) {
            return ("Chưa có giá", false)
        }
        if let valued = try? priceStore.value(of: [.coin(id: row.id, quantity: quantity)], in: context),
           let amount = valued.amount {
            return (amounts.amount(amount), false)
        }
        return ("Chưa có giá", false)
    }

    private var noPriceRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Chưa có giá. Hãy kiểm tra mạng rồi thử lại.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if priceStore.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Thử lại") {
                    onRetryPrice()
                }
                .font(AppFont.labelStrong)
                .foregroundStyle(.primary)
                .buttonStyle(.plain)
                .frame(minHeight: 44)
            }
        }
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Chỉ gửi mã tài sản khi lấy giá, không gửi số lượng.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            switch category {
            case .gold:
                Text("Giá tham khảo từ vang.today")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            case .crypto:
                if let url = URL(string: "https://www.coingecko.com") {
                    Link("Giá từ CoinGecko", destination: url)
                        .font(AppFont.label)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
        }
        .padding(.top, 2)
    }
}

struct CoinPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let existingIDs: Set<String>
    let onSelect: (Coin) -> Void

    @State private var searchText = ""

    private var filteredCoins: [Coin] {
        let query = LedgerFormat.normalizeForSearch(searchText)
        guard !query.isEmpty else { return Coins.all }
        return Coins.all.filter { coin in
            LedgerFormat.normalizeForSearch(coin.symbol).contains(query)
                || LedgerFormat.normalizeForSearch(coin.name).contains(query)
                || LedgerFormat.normalizeForSearch(coin.id).contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filteredCoins) { coin in
                    let alreadyAdded = existingIDs.contains(coin.id)
                    Button {
                        onSelect(coin)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: coin.symbol)
                                    .font(AppFont.rowTitle)
                                    .foregroundStyle(.primary)
                                Text(verbatim: coin.name)
                                    .font(AppFont.label)
                                    .foregroundStyle(LedgerColors.secondaryText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if alreadyAdded {
                                Image(systemName: "checkmark")
                                    .font(AppFont.labelStrong)
                                    .foregroundStyle(LedgerColors.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(alreadyAdded)
                    .opacity(alreadyAdded ? 0.5 : 1)
                    .accessibilityLabel("\(coin.symbol), \(coin.name)")
                    .accessibilityValue(alreadyAdded ? "Đã thêm" : "")
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
            .overlay {
                if filteredCoins.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Tìm đồng tiền"
            )
            .navigationTitle("Thêm đồng")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
