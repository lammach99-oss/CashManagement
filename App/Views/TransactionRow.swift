import CashCore
import SwiftUI

struct TransactionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var minimumMemoWidth: CGFloat = 80

    let snapshot: NoticeSnapshot
    let calendar: Calendar
    var showsDate: Bool = false

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        leadingBadge
                        textColumn
                            .frame(minWidth: minimumMemoWidth, idealWidth: minimumMemoWidth, alignment: .leading)
                        Spacer(minLength: 8)
                        trailingView
                    }
                    stacked
                }
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { [badgeSize] in $0[.leading] + badgeSize + 12 }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LedgerFormat.spoken(voiceOverLabel))
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                leadingBadge
                textColumn
            }
            trailingView
        }
    }

    @ViewBuilder
    private var trailingView: some View {
        if let amountText {
            amountView(amountText)
        } else if snapshot.needsReview {
            Text("Nhập")
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .layoutPriority(1)
        }
    }

    @ViewBuilder
    private var leadingBadge: some View {
        if !snapshot.needsReview, snapshot.transfer != nil {
            CategoryIcon(
                categoryID: nil,
                symbol: "arrow.left.arrow.right",
                placement: .none,
                size: badgeSize
            )
        } else if !snapshot.needsReview, let categoryID = snapshot.categoryID {
            CategoryIcon(
                categoryID: categoryID,
                placement: .none,
                size: badgeSize
            )
        } else {
            IconTile(
                symbol: badgeSymbol,
                size: badgeSize,
                tint: snapshot.needsReview ? LedgerColors.attention : .primary
            )
        }
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: LedgerFormat.displayNote(snapshot.rowTitle))
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            Text(verbatim: subtitleText)
                .font(AppFont.label)
                .monospacedDigit()
                .foregroundStyle(LedgerColors.secondaryText)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

            if snapshot.needsReview {
                status("Cần xem lại", symbol: "exclamationmark.circle", color: LedgerColors.attention)
            }

            if snapshot.possibleDuplicate {
                status("Có thể trùng", symbol: "doc.on.doc", color: LedgerColors.secondaryText)
            }
        }
    }

    private var moveRouteText: String? {
        guard snapshot.transfer == .betweenCards,
              let other = snapshot.otherCardName, !other.isEmpty else { return nil }
        let own: String?
        if let cardName = snapshot.cardName, !cardName.isEmpty {
            own = cardName
        } else if !snapshot.isManual, !snapshot.sourceName.isEmpty {
            own = snapshot.sourceName
        } else {
            own = nil
        }
        guard let own else { return nil }
        return snapshot.direction == .incoming ? "\(other) đến \(own)" : "\(own) đến \(other)"
    }

    private var subtitleText: String {
        let timestamp = showsDate
            ? LedgerFormat.dayMonth(snapshot.receivedAt, calendar: calendar)
            : LedgerFormat.time(snapshot.receivedAt, calendar: calendar)
        if let moveRouteText {
            return "\(moveRouteText), \(timestamp)"
        }
        if let transferCaption = snapshot.transferCaption, snapshot.singleLineMemo != nil {
            return "\(snapshot.sourceName), \(transferCaption), \(timestamp)"
        }
        if snapshot.transfer == nil, let categoryName = snapshot.categoryName, !categoryName.isEmpty {
            return "\(snapshot.sourceName), \(categoryName), \(timestamp)"
        }
        return "\(snapshot.sourceName), \(timestamp)"
    }

    private func status(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .symbolVariant(.none)
            Text(title)
        }
        .font(AppFont.label)
        .foregroundStyle(color)
    }

    private func amountView(_ text: String) -> some View {
        let color: Color
        if snapshot.possibleDuplicate {
            color = LedgerColors.secondaryText
        } else if snapshot.transfer != nil {
            color = .primary
        } else {
            color = snapshot.direction == .incoming ? LedgerColors.moneyIn : LedgerColors.moneyOut
        }
        return AmountText(value: text)
            .font(AppFont.strong)
            .foregroundStyle(color)
            .layoutPriority(1)
    }

    private var amountText: String? {
        guard let amount = snapshot.amount, let direction = snapshot.direction else {
            return nil
        }
        return LedgerFormat.signedPlainAmount(amount, direction: direction)
    }

    private var badgeSymbol: String {
        if snapshot.needsReview {
            return "ellipsis"
        }
        switch snapshot.direction {
        case .incoming: return "arrow.down"
        case .outgoing: return "arrow.up"
        case nil: return "ellipsis"
        }
    }

    private var voiceOverLabel: String {
        var parts: [String] = []
        if snapshot.hidesUnrecognizedNotice {
            parts.append(LedgerFormat.displayNote(snapshot.rowTitle))
        } else if let transferCaption = snapshot.transferCaption {
            parts.append(transferCaption)
            if let amount = snapshot.amount, let direction = snapshot.direction {
                parts.append(LedgerFormat.spoken(LedgerFormat.signedAmount(amount, direction: direction)))
            }
            if let memo = snapshot.singleLineMemo {
                parts.append(LedgerFormat.displayNote(memo))
            }
        } else if let amount = snapshot.amount, let direction = snapshot.direction {
            parts.append(direction == .incoming ? "Tiền vào" : "Tiền ra")
            parts.append(LedgerFormat.spoken(LedgerFormat.signedAmount(amount, direction: direction)))
            if let memo = snapshot.singleLineMemo {
                parts.append(LedgerFormat.displayNote(memo))
            }
        } else {
            parts.append(LedgerFormat.displayNote(snapshot.rowTitle))
        }
        if snapshot.transfer == nil, let categoryName = snapshot.categoryName, !categoryName.isEmpty {
            parts.append(categoryName)
        }
        let origin = moveRouteText ?? snapshot.sourceName
        if showsDate {
            parts.append("\(origin), \(LedgerFormat.shortDate(snapshot.receivedAt, calendar: calendar))")
        } else {
            parts.append("\(origin) lúc \(LedgerFormat.time(snapshot.receivedAt, calendar: calendar))")
        }
        if snapshot.needsReview {
            parts.append("cần xem lại")
        }
        if snapshot.possibleDuplicate {
            parts.append("có thể trùng")
        }
        return parts.joined(separator: ", ") + "."
    }
}
