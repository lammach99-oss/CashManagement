import CashCore
import SwiftData
import SwiftUI

enum WalletNoteDisplayPreview: Equatable {
    case remaining(Int64)
    case shortfall(Int64)
    case owed(Int64)
}

/// Reusable horizontal (or accessibility-stacked) strip of coloured wallet notes,
/// optional credit cards, and "Chỉ ghi lại". Used in QuickEntrySheet, CreditFormSheet, and CreditPaySheet.
struct WalletNotesStrip: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let title: String
    let cards: [AssetSnapshot]
    let creditCards: [CreditSnapshot]
    let selectedCard: CardChoice
    let previewForAsset: (AssetSnapshot) -> WalletNoteDisplayPreview?
    let previewForCredit: (CreditSnapshot) -> WalletNoteDisplayPreview?
    let onSelect: (CardChoice) -> Void

    init(
        title: String,
        cards: [AssetSnapshot],
        creditCards: [CreditSnapshot] = [],
        selectedCard: CardChoice,
        previewForAsset: @escaping (AssetSnapshot) -> WalletNoteDisplayPreview? = { _ in nil },
        previewForCredit: @escaping (CreditSnapshot) -> WalletNoteDisplayPreview? = { _ in nil },
        onSelect: @escaping (CardChoice) -> Void
    ) {
        self.title = title
        self.cards = cards
        self.creditCards = creditCards
        self.selectedCard = selectedCard
        self.previewForAsset = previewForAsset
        self.previewForCredit = previewForCredit
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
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
                    .onChange(of: creditCards) { _, _ in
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
            WalletNoteItemButton(
                name: card.name,
                colorIndex: card.colorIndex,
                leadingSymbol: nil,
                defaultBottomText: card.updatedAt != nil ? LedgerFormat.unsignedAmount(card.amount) : "Chưa nhập",
                isSelected: isSelected,
                preview: isSelected ? previewForAsset(card) : nil,
                fullWidth: fullWidth
            ) {
                onSelect(choice)
            }
            .id(choice)
        }

        ForEach(creditCards) { credit in
            let choice = CardChoice.credit(credit.id)
            let isSelected = selectedCard == choice
            let currentText = credit.status.owed < 0
                ? "Dư có \(LedgerFormat.unsignedAmount(-credit.status.owed))"
                : "Nợ \(LedgerFormat.unsignedAmount(credit.status.owed))"
            WalletNoteItemButton(
                name: credit.name,
                colorIndex: credit.colorIndex,
                leadingSymbol: "creditcard",
                defaultBottomText: currentText,
                isSelected: isSelected,
                preview: isSelected ? previewForCredit(credit) : nil,
                fullWidth: fullWidth
            ) {
                onSelect(choice)
            }
            .id(choice)
        }

        let isNoneSelected = selectedCard == .none
        RecordOnlyNoteItemButton(
            isSelected: isNoneSelected,
            fullWidth: fullWidth
        ) {
            onSelect(.none)
        }
        .id(CardChoice.none)
    }
}

private struct WalletNoteItemButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let name: String
    let colorIndex: Int
    let leadingSymbol: String?
    let defaultBottomText: String
    let isSelected: Bool
    let preview: WalletNoteDisplayPreview?
    let fullWidth: Bool
    let action: () -> Void

    private var voiceOverLabel: String {
        let prefix = leadingSymbol != nil ? "Thẻ tín dụng \(name)" : name
        switch preview {
        case .remaining(let remaining):
            return "\(prefix), còn \(LedgerFormat.unsignedAmount(remaining))."
        case .shortfall(let missing):
            return "\(prefix), thiếu \(LedgerFormat.unsignedAmount(missing))."
        case .owed(let owed):
            if owed < 0 {
                return "\(prefix), dư có \(LedgerFormat.unsignedAmount(-owed))."
            }
            return "\(prefix), nợ \(LedgerFormat.unsignedAmount(owed))."
        case nil:
            return "\(prefix), \(defaultBottomText)."
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 4) {
                    if let leadingSymbol {
                        Image(systemName: leadingSymbol)
                            .font(AppFont.caption)
                            .foregroundStyle(LedgerColors.onNote)
                            .accessibilityHidden(true)
                    }

                    Text(verbatim: name)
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
                    LedgerColors.note(colorIndex)
                    GuillochePattern(colorIndex: colorIndex)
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
        .accessibilityLabel(voiceOverLabel)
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

        case .owed(let owed):
            let text = owed < 0
                ? "Dư có \(LedgerFormat.unsignedAmount(-owed))"
                : "Nợ \(LedgerFormat.unsignedAmount(owed))"
            Text(verbatim: text)
                .font(AppFont.captionStrong)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onNote)
                .lineLimit(fullWidth ? nil : 1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: false, vertical: fullWidth)
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: text)

        case nil:
            Text(verbatim: defaultBottomText)
                .font(AppFont.caption)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.onNote)
                .lineLimit(fullWidth ? nil : 1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: fullWidth)
        }
    }
}

private struct RecordOnlyNoteItemButton: View {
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
        .accessibilityLabel("Chỉ ghi lại, ví giữ nguyên.")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
