import CashCore
import SwiftData
import SwiftUI

struct BudgetSection: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let budgets: [BudgetSnapshot]
    let isCurrentMonth: Bool
    let onSelect: (BudgetSnapshot) -> Void
    let onManage: () -> Void

    var body: some View {
        if !budgets.isEmpty || isCurrentMonth {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader

                if budgets.isEmpty {
                    emptyRow
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(budgets.enumerated()), id: \.element.id) { index, snapshot in
                            BudgetSectionRow(snapshot: snapshot) {
                                onSelect(snapshot)
                            }

                            if index < budgets.count - 1 {
                                Rectangle()
                                    .fill(LedgerColors.separator)
                                    .frame(height: 0.5)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var sectionHeader: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                headerTitle
                if !budgets.isEmpty {
                    manageButton
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                headerTitle
                Spacer(minLength: 8)
                if !budgets.isEmpty {
                    manageButton
                }
            }
        }
    }

    private var headerTitle: some View {
        Text("Ngân sách")
            .font(AppFont.sectionHeading)
            .foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
    }

    private var manageButton: some View {
        Button(action: onManage) {
            Text("Quản lý")
                .font(AppFont.labelStrong)
                .foregroundStyle(.primary)
                .frame(minHeight: 44, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -10)
        .accessibilityLabel("Quản lý ngân sách")
    }

    private var emptyRow: some View {
        Button(action: onManage) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Đặt ngân sách tháng")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Giới hạn chi tiêu mỗi tháng, nhắc khi đạt 80% và khi vượt mức.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .symbolVariant(.none)
                    .font(AppFont.caption)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Đặt ngân sách tháng. Giới hạn chi tiêu mỗi tháng, nhắc khi đạt 80 phần trăm và khi vượt mức.")
    }
}

private struct BudgetSectionRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let snapshot: BudgetSnapshot
    let action: () -> Void

    private var state: BudgetState { snapshot.state }

    private var ratioText: String {
        let spent = LedgerFormat.displayPlainAmount(state.spent)
        let limit = LedgerFormat.displayPlainAmount(state.limit)
        return "\(spent) / \(limit)"
    }

    private var statusText: String {
        if state.spent > state.limit {
            let over = Int64(clamping: Int128(state.spent) - Int128(state.limit))
            return "Vượt \(LedgerFormat.displayPlainAmount(over))"
        }
        let remaining = state.limit - state.spent
        return "Còn \(LedgerFormat.displayPlainAmount(remaining))"
    }

    private var statusColor: Color {
        state.level == .over ? LedgerColors.moneyOut : LedgerColors.secondaryText
    }

    private var percentColor: Color {
        switch state.level {
        case .ok: return LedgerColors.secondaryText
        case .near: return LedgerColors.attention
        case .over: return LedgerColors.secondaryText
        }
    }

    private var trackColor: Color {
        switch state.level {
        case .ok: return LedgerColors.accent
        case .near: return LedgerColors.attention
        case .over: return LedgerColors.moneyOut
        }
    }

    private var usedFraction: Double {
        guard state.limit > 0 else { return 0 }
        return min(1.0, max(0.0, Double(state.spent) / Double(state.limit)))
    }

    private var voiceOverLabel: String {
        if LedgerFormat.hidesAmounts {
            let warning: String
            switch state.level {
            case .ok: warning = ""
            case .near: warning = "sắp hết ngân sách, "
            case .over: warning = "vượt ngân sách, "
            }
            return "\(snapshot.name), \(LedgerFormat.maskedAmountSpoken), \(warning)đã dùng \(state.percent) phần trăm"
        }

        let spent = LedgerFormat.unsignedAmount(state.spent)
        let limit = LedgerFormat.unsignedAmount(state.limit)
        let difference: String
        if state.spent > state.limit {
            let over = Int64(clamping: Int128(state.spent) - Int128(state.limit))
            difference = "vượt \(LedgerFormat.unsignedAmount(over))"
        } else {
            let remaining = state.limit - state.spent
            difference = "còn \(LedgerFormat.unsignedAmount(remaining))"
        }
        let nearNote = state.level == .near ? ", sắp hết ngân sách" : ""
        return "\(snapshot.name), đã chi \(spent) trên \(limit), \(difference), đã dùng \(state.percent) phần trăm\(nearNote)"
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                topLine

                statusLine

                BudgetProgressTrack(fraction: usedFraction, fillColor: trackColor)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(voiceOverLabel)
        .accessibilityHint("Chạm để sửa ngân sách")
    }

    @ViewBuilder
    private var topLine: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: snapshot.name)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: ratioText)
                    .font(AppFont.tableStrong)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(verbatim: snapshot.name)
                    .font(AppFont.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(verbatim: ratioText)
                    .font(AppFont.tableStrong)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
            }
        }
    }

    private var statusLine: some View {
        let primaryPart: Text = Text(verbatim: statusText).foregroundStyle(statusColor)
        let separator: Text = Text(verbatim: ", ").foregroundStyle(LedgerColors.secondaryText)
        let percentPart: Text = Text(verbatim: "đã dùng \(state.percent)%").foregroundStyle(percentColor)
        return Text("\(primaryPart)\(separator)\(percentPart)")
            .font(AppFont.label)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct BudgetProgressTrack: View {
    let fraction: Double
    let fillColor: Color

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let fillWidth = fraction > 0 ? min(width, max(3, width * fraction)) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LedgerColors.separator)

                if fillWidth > 0 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: fillWidth)
                }
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
