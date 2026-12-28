import CashCore
import SwiftData
import SwiftUI

/// Plain row with a native menu listing wallets, optional credit cards, and "Chỉ ghi lại",
/// showing what is left and any warnings directly below.
/// Used in QuickEntrySheet, CreditFormSheet, and CreditPaySheet.
struct WalletNotesStrip: View {
    @Environment(SheetAmounts.self) private var sheetAmounts: SheetAmounts?
    private var amounts: SheetAmounts { sheetAmounts ?? SheetAmounts() }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let cards: [AssetSnapshot]
    let creditCards: [CreditSnapshot]
    let selectedCard: CardChoice
    let unavailableCardName: String?
    let preview: WalletPreview?
    let allowsNone: Bool
    let emptySelectionTitle: String
    let onSwap: (() -> Void)?
    let onSelect: (CardChoice) -> Void

    init(
        title: String,
        cards: [AssetSnapshot],
        creditCards: [CreditSnapshot] = [],
        selectedCard: CardChoice,
        unavailableCardName: String? = nil,
        preview: WalletPreview?,
        allowsNone: Bool = true,
        emptySelectionTitle: String = "Chỉ ghi lại",
        onSwap: (() -> Void)? = nil,
        onSelect: @escaping (CardChoice) -> Void
    ) {
        self.title = title
        self.cards = cards
        self.creditCards = creditCards
        self.selectedCard = selectedCard
        self.unavailableCardName = unavailableCardName
        self.preview = preview
        self.allowsNone = allowsNone
        self.emptySelectionTitle = emptySelectionTitle
        self.onSwap = onSwap
        self.onSelect = onSelect
    }

    private var selectedAsset: AssetSnapshot? {
        guard case .asset(let id) = selectedCard else { return nil }
        return cards.first { $0.id == id }
    }

    private var selectedCredit: CreditSnapshot? {
        guard case .credit(let id) = selectedCard else { return nil }
        return creditCards.first { $0.id == id }
    }

    private var unavailableValueText: String {
        if let unavailableCardName, !unavailableCardName.isEmpty {
            return "\(unavailableCardName), không nhận giao dịch mới"
        }
        return "Không nhận giao dịch mới"
    }

    private var selectedValueText: String {
        switch selectedCard {
        case .asset:
            guard let card = selectedAsset else { return unavailableValueText }
            if case .remaining(let remaining) = preview {
                return "\(card.name), còn \(amounts.plain(remaining))"
            }
            if card.updatedAt != nil {
                return "\(card.name), còn \(amounts.plain(card.amount))"
            }
            return "\(card.name), chưa nhập"

        case .credit:
            guard let credit = selectedCredit else { return unavailableValueText }
            let owed: Int64
            if case .owed(let projected) = preview {
                owed = projected
            } else {
                owed = credit.status.owed
            }
            if owed < 0 {
                return "\(credit.name), dư có \(magnitude(owed))"
            }
            return "\(credit.name), nợ \(amounts.plain(owed))"

        case .none:
            return emptySelectionTitle
        }
    }

    private var warningText: String? {
        if case .missing(let missing) = preview {
            return "Thiếu \(amounts.amount(missing))"
        }
        if let credit = selectedCredit, let limit = credit.limit, limit > 0 {
            let owed: Int64
            if case .owed(let projected) = preview {
                owed = projected
            } else {
                owed = credit.status.owed
            }
            if owed > limit {
                return "Vượt hạn mức \(amounts.amount(owed - limit))"
            }
        }
        return nil
    }

    private var voiceOverValue: String {
        var parts = [selectedValueText]
        if let warningText {
            parts.append(warningText)
        }
        return LedgerFormat.spoken(parts.joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                if !cards.isEmpty {
                    Section("Ví") {
                        ForEach(cards) { card in
                            let choice = CardChoice.asset(card.id)
                            Button {
                                onSelect(choice)
                            } label: {
                                Text(verbatim: card.name)
                                Text(verbatim: walletMenuSubtitle(card))
                                if selectedCard == choice {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if !creditCards.isEmpty {
                    Section("Thẻ tín dụng") {
                        ForEach(creditCards) { credit in
                            let choice = CardChoice.credit(credit.id)
                            Button {
                                onSelect(choice)
                            } label: {
                                Text(verbatim: credit.name)
                                Text(verbatim: creditMenuSubtitle(credit))
                                if selectedCard == choice {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if let onSwap {
                    Section {
                        Button {
                            onSwap()
                        } label: {
                            Label("Đổi chiều", systemImage: "arrow.up.arrow.down")
                        }
                    }
                }

                if allowsNone {
                    Section {
                        Button {
                            onSelect(.none)
                        } label: {
                            Text("Chỉ ghi lại")
                            Text("Ví giữ nguyên")
                            if selectedCard == .none {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                rowLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(voiceOverValue)

            if let warningText {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle")
                        .symbolVariant(.none)
                        .accessibilityHidden(true)
                    Text(verbatim: warningText)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.moneyOut)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(LedgerFormat.spoken(warningText))
            }
        }
    }

    @ViewBuilder
    private var rowLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: selectedValueText)
                        .font(AppFont.rowTitle)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .symbolVariant(.none)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: title)
                    .font(AppFont.body)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 8)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(verbatim: selectedValueText)
                        .font(AppFont.rowTitle)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(unavailableCardName == nil ? 1 : 3)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down")
                        .symbolVariant(.none)
                        .font(AppFont.caption)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private func magnitude(_ value: Int64) -> String {
        amounts.hidden ? LedgerFormat.maskedAmount : value.magnitude.formatted(.number.locale(LedgerFormat.locale))
    }

    private func walletMenuSubtitle(_ card: AssetSnapshot) -> String {
        guard card.updatedAt != nil else { return "Chưa nhập" }
        return "Còn \(amounts.plain(card.amount))"
    }

    private func creditMenuSubtitle(_ credit: CreditSnapshot) -> String {
        if credit.status.owed < 0 {
            return "Dư có \(magnitude(credit.status.owed))"
        }
        return "Nợ \(amounts.plain(credit.status.owed))"
    }
}
