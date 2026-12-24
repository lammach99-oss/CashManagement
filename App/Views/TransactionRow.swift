import CashCore
import SwiftUI

struct TransactionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var badgeSize: CGFloat = 32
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
                    HStack(spacing: 12) {
                        leadingBadge
                        // Measure the space needed for a column, independent of memo length.
                        textColumn
                            .frame(minWidth: minimumMemoWidth, idealWidth: minimumMemoWidth, alignment: .leading)
                        Spacer(minLength: 8)
                        if let amountText {
                            amountView(amountText)
                        }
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
            if let amountText {
                amountView(amountText)
            }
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
                tint: snapshot.needsReview || snapshot.direction == nil ? LedgerColors.attention : .primary
            )
        }
    }

    private var transferCaption: String? {
        CreditFormat.transferCaption(for: snapshot)
    }

    private var displayTitle: String {
        if snapshot.hidesUnrecognizedNotice { return snapshot.rowTitle }
        if let transferCaption, snapshot.singleLineMemo == nil {
            return transferCaption
        }
        return snapshot.rowTitle
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: displayTitle)
                .font(AppFont.body)
                .foregroundStyle(.primary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)

            Text(verbatim: subtitleText)
                .font(AppFont.label)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

            if snapshot.needsReview {
                status("Cần xem lại", symbol: "exclamationmark.circle")
            }

            if snapshot.possibleDuplicate {
                status("Có thể trùng", symbol: "doc.on.doc")
            }
        }
    }

    private var subtitleText: String {
        let timestamp = showsDate
            ? LedgerFormat.dayMonth(snapshot.receivedAt, calendar: calendar)
            : LedgerFormat.time(snapshot.receivedAt, calendar: calendar)
        if let transferCaption, snapshot.singleLineMemo != nil {
            return "\(snapshot.sourceName) · \(transferCaption) · \(timestamp)"
        }
        if snapshot.transfer == nil, let categoryName = snapshot.categoryName, !categoryName.isEmpty {
            return "\(snapshot.sourceName) · \(categoryName) · \(timestamp)"
        }
        return "\(snapshot.sourceName) · \(timestamp)"
    }

    private func status(_ title: String, symbol: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(title)
        }
        .font(AppFont.label)
        .foregroundStyle(LedgerColors.attention)
    }

    private func amountView(_ text: String) -> some View {
        let color: Color
        if snapshot.possibleDuplicate {
            color = .secondary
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
        return LedgerFormat.signedAmount(amount, direction: direction)
    }

    private var badgeSymbol: String {
        if snapshot.needsReview {
            return "exclamationmark"
        }
        switch snapshot.direction {
        case .incoming: return "arrow.down.left"
        case .outgoing: return "arrow.up.right"
        case nil: return "exclamationmark"
        }
    }

    private var voiceOverLabel: String {
        var parts: [String] = []
        if snapshot.hidesUnrecognizedNotice {
            parts.append(snapshot.rowTitle)
        } else if let transferCaption {
            parts.append(transferCaption)
            if let amountText {
                parts.append(LedgerFormat.spoken(amountText))
            }
            if let memo = snapshot.singleLineMemo {
                parts.append(memo)
            }
        } else if let amountText, let direction = snapshot.direction {
            parts.append(direction == .incoming ? "Tiền vào" : "Tiền ra")
            parts.append(LedgerFormat.spoken(amountText))
            if let memo = snapshot.singleLineMemo {
                parts.append(memo)
            }
        } else {
            parts.append(snapshot.rowTitle)
        }
        if snapshot.transfer == nil, let categoryName = snapshot.categoryName, !categoryName.isEmpty {
            parts.append(categoryName)
        }
        if showsDate {
            parts.append("\(snapshot.sourceName), \(LedgerFormat.shortDate(snapshot.receivedAt, calendar: calendar))")
        } else {
            parts.append("\(snapshot.sourceName) lúc \(LedgerFormat.time(snapshot.receivedAt, calendar: calendar))")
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
