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
}

struct QuantityEntrySection: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let asset: AssetSnapshot
    @Binding var category: QuantityCategory
    @Binding var goldText: String
    @Binding var coinRows: [CoinEntryRow]
    var focusedField: FocusState<QuantityFieldFocus?>.Binding
    let goldUnitValue: HoldingValue?
    let activeGoldKind: GoldKind?
    let missingCoinIDs: Set<String>
    let showsCryptoNoPrice: Bool
    let referenceNow: Date
    let onOpenGoldHistory: (GoldKind) -> Void
    let onAddCoinTapped: () -> Void
    let onRetryPrice: () -> Void

    @State private var revealedFields: Set<QuantityFieldFocus> = []

    private var priceStore: PriceStore { PriceStore.shared }

    private static let coinsByID: [String: Coin] = Dictionary(
        uniqueKeysWithValues: Coins.all.map { ($0.id, $0) }
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if asset.holdings.isEmpty && !asset.usesGoldTrades {
                WalletSegmentedControl(
                    options: QuantityCategory.allCases,
                    selection: category,
                    title: \.title
                ) { newCategory in
                    guard newCategory != category else { return }
                    focusedField.wrappedValue = nil
                    category = newCategory
                }
            }

            switch category {
            case .gold:
                goldSection
            case .crypto:
                cryptoSection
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

        VStack(alignment: .leading, spacing: 12) {
            if asset.usesGoldTrades {
                let heldChiText = LedgerFormat.displayQuantity(heldChi, unit: "chỉ")
                VStack(alignment: .leading, spacing: 8) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Số chỉ")
                                .font(AppFont.strong)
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
                                .font(AppFont.strong)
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
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .accessibilityElement(children: .combine)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    goldInputRow

                    Text("1 lượng = 10 chỉ")
                        .font(AppFont.label)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                if asset.usesGoldTrades {
                    ForEach(asset.goldPositions, id: \.kind) { position in
                        let kind = LedgerFormat.goldKindName(position.kind)
                        let quantity = LedgerFormat.displayQuantity(position.chi)
                        let price = position.quote.map { "Mua vào " + LedgerFormat.unsignedAmount($0.price.buy / 10) + "/chỉ" }
                        let line = "\(kind) · \(quantity) chỉ · \(price ?? "Chưa có giá")"
                        Text(verbatim: line)
                            .font(AppFont.labelMedium)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel(LedgerFormat.spoken(line))
                        if let source = LedgerFormat.goldPriceSource(position, now: referenceNow) {
                            Text(verbatim: source)
                                .font(AppFont.label)
                                .foregroundStyle(LedgerColors.attention)
                        }
                    }
                } else if let pricePerChi = goldUnitValue?.amount {
                    let kind = activeGoldKind ?? goldUnitValue?.goldKind ?? asset.goldKind ?? .sjc
                    Text(verbatim: LedgerFormat.goldBuyPerChiLine(kind: kind, pricePerChi: pricePerChi))
                        .font(AppFont.labelMedium)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let priceDate = goldUnitValue?.priceDate {
                        Text(verbatim: "Cập nhật \(LedgerFormat.priceUpdated(priceDate, now: referenceNow, calendar: calendar))")
                            .font(AppFont.label)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    noPriceRow
                }
            }
            .padding(.horizontal, 4)

            NavigationLink(value: GoldTradesRoute()) {
                HStack(spacing: 10) {
                    Image(systemName: "book.closed")
                        .font(AppFont.strong)
                        .foregroundStyle(LedgerColors.accent)
                        .accessibilityHidden(true)

                    Text("Sổ vàng")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Image(systemName: "chevron.right")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(minHeight: 48)
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.985, pressedOpacity: 0.92))
            .simultaneousGesture(TapGesture().onEnded {
                focusedField.wrappedValue = nil
            })

            Button {
                focusedField.wrappedValue = nil
                onOpenGoldHistory(activeGoldKind ?? goldUnitValue?.goldKind ?? asset.goldKind ?? .sjc)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chart.line.uptrend.xyaxis")
                        .font(AppFont.strong)
                        .foregroundStyle(LedgerColors.accent)
                        .accessibilityHidden(true)

                    Text("Lịch sử giá vàng")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Image(systemName: "chevron.right")
                        .font(AppFont.labelStrong)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(minHeight: 48)
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.985, pressedOpacity: 0.92))
        }
    }

    @ViewBuilder
    private var goldInputRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                Text("Số chỉ")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                goldTextField(alignment: .leading)
            }
        } else {
            HStack(spacing: 12) {
                Text("Số chỉ")
                    .font(AppFont.strong)
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                goldTextField(alignment: .trailing)
                    .frame(maxWidth: 160)
            }
        }
    }

    @ViewBuilder
    private func goldTextField(alignment: TextAlignment) -> some View {
        let isMasked = LedgerFormat.hidesAmounts
            && !goldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && focusedField.wrappedValue != .gold
            && !revealedFields.contains(.gold)
        if isMasked {
            Button {
                revealedFields.insert(.gold)
                Task { @MainActor in
                    focusedField.wrappedValue = .gold
                }
            } label: {
                Text(verbatim: LedgerFormat.maskedAmount)
                    .font(AppFont.heading)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LedgerColors.canvas,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Số chỉ, \(LedgerFormat.maskedAmountSpoken)")
            .accessibilityHint("Chạm để nhập số chỉ")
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
                    LedgerColors.canvas,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .accessibilityLabel("Số chỉ")
        }
    }

    @ViewBuilder
    private var cryptoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !coinRows.isEmpty {
                VStack(spacing: 0) {
                    ForEach($coinRows) { $row in
                        coinEntryRow($row)
                        if row.id != coinRows.last?.id {
                            Divider()
                                .padding(.leading, 16)
                        }
                    }
                }
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
            }

            Button {
                focusedField.wrappedValue = nil
                onAddCoinTapped()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(LedgerColors.accent)
                        .accessibilityHidden(true)
                    Text("Thêm đồng")
                        .font(AppFont.strong)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(minHeight: 48)
                .background(
                    LedgerColors.surface,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(TactilePressStyle(pressedScale: 0.985, pressedOpacity: 0.92))

            if showsCryptoNoPrice || !missingCoinIDs.isEmpty {
                noPriceRow
                    .padding(.horizontal, 4)
            }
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
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)
                        Text(verbatim: name)
                            .font(AppFont.label)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    removeCoinButton(id: coinID, name: name)
                }

                coinTextField(row: row, symbol: symbol, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: symbol)
                            .font(AppFont.strong)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(verbatim: name)
                            .font(AppFont.caption)
                            .foregroundStyle(.secondary)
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
                    .foregroundStyle(status.isError ? LedgerColors.attention : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(LedgerFormat.spoken(status.text))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func coinTextField(
        row: Binding<CoinEntryRow>,
        symbol: String,
        alignment: TextAlignment
    ) -> some View {
        let field = QuantityFieldFocus.coin(row.wrappedValue.id)
        let isMasked = LedgerFormat.hidesAmounts
            && !row.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && focusedField.wrappedValue != field
            && !revealedFields.contains(field)
        if isMasked {
            Button {
                revealedFields.insert(field)
                Task { @MainActor in
                    focusedField.wrappedValue = field
                }
            } label: {
                Text(verbatim: LedgerFormat.maskedAmount)
                    .font(AppFont.strong)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: alignment == .trailing ? .trailing : .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        LedgerColors.canvas,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Số lượng \(symbol), \(LedgerFormat.maskedAmountSpoken)")
            .accessibilityHint("Chạm để nhập số lượng")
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
                    LedgerColors.canvas,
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
            Image(systemName: "minus.circle.fill")
                .font(AppFont.heading)
                .foregroundStyle(.secondary)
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
            return ("Số lượng không hợp lệ.", true)
        }
        guard quantity > 0 else {
            return ("Nhập số lượng lớn hơn 0.", true)
        }
        if missingCoinIDs.contains(row.id) {
            return ("Chưa có giá", false)
        }
        if let valued = try? priceStore.value(of: [.coin(id: row.id, quantity: quantity)], in: context),
           let amount = valued.amount {
            return (LedgerFormat.displayAmount(amount), false)
        }
        return ("Chưa có giá", false)
    }

    private var noPriceRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Chưa có giá. Hãy kiểm tra mạng rồi thử lại.")
                .font(AppFont.label)
                .foregroundStyle(.secondary)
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
                .foregroundStyle(LedgerColors.accent)
                .buttonStyle(.plain)
            }
        }
    }

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Chỉ gửi mã tài sản khi lấy giá, không gửi số lượng.")
                .font(AppFont.label)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            switch category {
            case .gold:
                Text("Giá tham khảo từ vang.today")
                    .font(AppFont.label)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .crypto:
                if let url = URL(string: "https://www.coingecko.com") {
                    Link("Giá từ CoinGecko", destination: url)
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 4)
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
                                    .font(AppFont.strong)
                                    .foregroundStyle(.primary)
                                Text(verbatim: coin.name)
                                    .font(AppFont.label)
                                    .foregroundStyle(.secondary)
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
                    .opacity(alreadyAdded ? 0.55 : 1)
                    .accessibilityLabel("\(coin.symbol), \(coin.name)")
                    .accessibilityValue(alreadyAdded ? "Đã thêm" : "")
                    .listRowBackground(LedgerColors.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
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
