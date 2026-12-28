import CashCore
import SwiftData
import SwiftUI

struct MovePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context

    let noticeID: PersistentIdentifier
    let calendar: Calendar

    @State private var current: NoticeSnapshot?
    @State private var suggestions: [NoticeSnapshot] = []
    @State private var cards: [AssetSnapshot] = []
    @State private var referenceNow = Date()
    @State private var errorMessage: String?

    private var isMove: Bool {
        current?.transfer == .betweenCards
    }

    private var isJoined: Bool {
        current?.joined == true
    }

    private var hasError: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                Text("Chuyển giữa các thẻ không tính vào thu nhập hay chi tiêu.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)

                if isMove {
                    unmarkRow
                }

                if !suggestions.isEmpty {
                    suggestionsSection
                }

                if !isJoined {
                    otherCardsSection
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(LedgerColors.canvas)
            .readableColumn()
            .navigationTitle("Chuyển giữa các thẻ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") {
                        dismiss()
                    }
                }
            }
            .alert("Lỗi dữ liệu", isPresented: hasError) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .onLedgerRefresh { load() }
        .holdsSync()
        .presentationDetents([.medium, .large])
    }

    private var unmarkRow: some View {
        Button {
            mark(otherCard: nil)
        } label: {
            Text("Bỏ đánh dấu chuyển thẻ")
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
        .listRowSeparatorTint(LedgerColors.separator)
        .listRowBackground(LedgerColors.canvas)
    }

    private var suggestionsSection: some View {
        Section {
            ForEach(suggestions) { peer in
                MoveSuggestionRow(
                    peer: peer,
                    now: referenceNow,
                    calendar: calendar
                ) {
                    join(peer)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                .listRowSeparatorTint(LedgerColors.separator)
                .listRowBackground(LedgerColors.canvas)
            }
        } header: {
            Text("Có thể cùng một lần chuyển")
                .font(AppFont.sectionHeading)
                .foregroundStyle(LedgerColors.accent)
                .textCase(nil)
        }
    }

    private var otherCardsSection: some View {
        Section {
            if cards.isEmpty {
                Text("Chưa có thẻ khác phù hợp.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparator(.hidden)
                    .listRowBackground(LedgerColors.canvas)
            } else {
                ForEach(cards) { card in
                    let isSelected = isMove && current?.otherCardID == card.id
                    let subtitle = card.updatedAt != nil
                        ? "Còn \(LedgerFormat.displayPlainAmount(card.amount))"
                        : "Chưa nhập"

                    Button {
                        mark(otherCard: card.id)
                    } label: {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: card.name)
                                    .font(isSelected ? AppFont.strong : AppFont.rowTitle)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(verbatim: subtitle)
                                    .font(AppFont.label)
                                    .monospacedDigit()
                                    .foregroundStyle(LedgerColors.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            if isSelected {
                                Image(systemName: "checkmark")
                                    .symbolVariant(.none)
                                    .font(AppFont.labelStrong)
                                    .foregroundStyle(LedgerColors.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.vertical, 4)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LedgerFormat.spoken("\(card.name), \(subtitle)"))
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    .listRowSeparatorTint(LedgerColors.separator)
                    .listRowBackground(LedgerColors.canvas)
                }
            }
        } header: {
            Text("Thẻ còn lại")
                .font(AppFont.sectionHeading)
                .foregroundStyle(LedgerColors.accent)
                .textCase(nil)
        }
    }

    @MainActor
    private func load() {
        referenceNow = Date()
        do {
            let record = try EntryStore.record(noticeID, in: context)
            current = NoticeSnapshot(record)
            suggestions = try NoticeStore.moveSuggestions(for: noticeID, in: context)
            let ownRole = BankSource(rawValue: record.source)?.profile.wallet
            let ownCardID = record.card?.persistentModelID
            cards = try EntryStore.cards(in: context).filter { card in
                if let ownRole, card.role == ownRole { return false }
                if let ownCardID, card.id == ownCardID { return false }
                return true
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func join(_ peer: NoticeSnapshot) {
        do {
            try NoticeStore.joinMove(noticeID, with: peer.id, in: context)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func mark(otherCard id: PersistentIdentifier?) {
        do {
            try NoticeStore.markMove(noticeID, otherCard: id, in: context)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct MoveSuggestionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let peer: NoticeSnapshot
    let now: Date
    let calendar: Calendar
    let action: () -> Void

    private var titleText: String {
        LedgerFormat.displayNote(peer.rowTitle)
    }

    private var subtitleText: String {
        let timeText = LedgerFormat.lastSyncDateTime(peer.receivedAt, now: now, calendar: calendar)
        return "\(peer.sourceName), \(timeText)"
    }

    private var amountText: String? {
        guard let amount = peer.amount, let direction = peer.direction else { return nil }
        return LedgerFormat.signedPlainAmount(amount, direction: direction)
    }

    private var voiceOverLabel: String {
        var parts = [titleText, subtitleText]
        if let amount = peer.amount, let direction = peer.direction {
            parts.append(LedgerFormat.signedAmount(amount, direction: direction))
        }
        return LedgerFormat.spoken(parts.joined(separator: ", "))
    }

    var body: some View {
        Button(action: action) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        textBlock
                        amountView
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        textBlock
                            .frame(maxWidth: .infinity, alignment: .leading)
                        amountView
                            .layoutPriority(1)
                    }
                }
            }
            .padding(.vertical, 2)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: titleText)
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            Text(verbatim: subtitleText)
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var amountView: some View {
        if let amountText {
            AmountText(value: amountText)
                .font(AppFont.strong)
                .foregroundStyle(peer.direction == .outgoing ? LedgerColors.moneyOut : .primary)
        }
    }
}
