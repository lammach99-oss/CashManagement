import CashCore
import SwiftUI

struct CalendarMonthView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let grid: MonthGrid
    let selectedDay: Date
    let calendar: Calendar
    let canSwipePrevious: Bool
    let canSwipeNext: Bool
    let onSelectDay: (Date) -> Void
    let onSwipePrevious: () -> Void
    let onSwipeNext: () -> Void

    private static let weekdayHeaders = ["T2", "T3", "T4", "T5", "T6", "T7", "CN"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(LedgerColors.accent)
                .frame(height: 1.5)
                .accessibilityHidden(true)

            if dynamicTypeSize.isAccessibilitySize {
                accessibilityDayList
            } else {
                standardMonthGrid
            }
        }
    }

    private var standardMonthGrid: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                ForEach(Self.weekdayHeaders, id: \.self) { label in
                    Text(verbatim: label)
                        .font(AppFont.axis)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 6)
            .accessibilityHidden(true)

            ForEach(Array(grid.weeks.enumerated()), id: \.offset) { _, week in
                HStack(spacing: 2) {
                    ForEach(week) { cell in
                        dayCell(cell)
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dx) > 40, abs(dx) > abs(dy) * 1.3 else { return }
                    if dx > 0, canSwipePrevious {
                        onSwipePrevious()
                    } else if dx < 0, canSwipeNext {
                        onSwipeNext()
                    }
                }
        )
    }

    @ViewBuilder
    private func dayCell(_ cell: CalendarDayCell) -> some View {
        let isSelected = cell.isInMonth && cell.date == selectedDay
        let amount = cellAmount(cell)

        let cellBody = VStack(spacing: 1) {
            Text(verbatim: "\(cell.day)")
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(dayNumberColor(cell: cell, isSelected: isSelected))

            if cell.hasGap && amount == nil {
                Image(systemName: "exclamationmark.circle")
                    .font(AppFont.axis)
                    .foregroundStyle(isSelected ? LedgerColors.onAccent : LedgerColors.attention)
            } else {
                Text(verbatim: amount?.text ?? " ")
                    .font(AppFont.axis)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .foregroundStyle(amountColor(amount: amount, isSelected: isSelected))
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, minHeight: 44)
        .overlay(alignment: .bottom) {
            if cell.hasGap && amount != nil {
                Circle()
                    .fill(isSelected ? LedgerColors.onAccent : LedgerColors.attention)
                    .frame(width: 4, height: 4)
                    .padding(.bottom, 1)
                    .accessibilityHidden(true)
            }
        }
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LedgerColors.accent)
            } else if cell.isToday && cell.isInMonth {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(LedgerColors.accent.opacity(0.35), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())

        if cell.isSelectable {
            Button {
                onSelectDay(cell.date)
            } label: {
                cellBody
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(dayAccessibilityLabel(cell))
        } else {
            cellBody
                .allowsHitTesting(false)
                .accessibilityHidden(!cell.isInMonth)
                .accessibilityLabel(cell.isInMonth ? futureDayAccessibilityLabel(cell) : "")
        }
    }

    private var accessibilityDayList: some View {
        let activeDays: [CalendarDayCell] = Array(
            grid.monthDays
                .filter { $0.isSelectable && ($0.hasActivity || $0.isToday || $0.date == selectedDay) }
                .reversed()
        )

        return VStack(alignment: .leading, spacing: 0) {
            if canSwipePrevious || canSwipeNext {
                HStack(spacing: 12) {
                    Button {
                        onSwipePrevious()
                    } label: {
                        Label("Tháng trước", systemImage: "chevron.left")
                            .font(AppFont.labelMedium)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSwipePrevious ? Color.primary : LedgerColors.mutedDay)
                    .disabled(!canSwipePrevious)

                    Spacer(minLength: 8)

                    Button {
                        onSwipeNext()
                    } label: {
                        HStack(spacing: 4) {
                            Text("Tháng sau")
                            Image(systemName: "chevron.right")
                        }
                        .font(AppFont.labelMedium)
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSwipeNext ? Color.primary : LedgerColors.mutedDay)
                    .disabled(!canSwipeNext)
                }
                .padding(.top, 4)

                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)
            }

            if activeDays.isEmpty {
                Text("Chưa có giao dịch trong tháng này.")
                    .font(AppFont.label)
                    .foregroundStyle(LedgerColors.secondaryText)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(activeDays.enumerated()), id: \.element.id) { index, cell in
                    let isSelected = cell.date == selectedDay
                    Button {
                        onSelectDay(cell.date)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: "\(LedgerFormat.weekdayName(cell.date, calendar: calendar)), \(LedgerFormat.dayMonth(cell.date, calendar: calendar))")
                                .font(isSelected ? AppFont.strong : AppFont.rowTitle)
                                .foregroundStyle(isSelected ? LedgerColors.onAccent : (cell.isSunday ? LedgerColors.moneyOut : .primary))

                            if cell.outgoing > 0 {
                                Text(verbatim: "Ra \(LedgerFormat.displayPlainAmount(cell.outgoing))")
                                    .font(AppFont.label)
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? LedgerColors.onAccent : LedgerColors.moneyOut)
                            }
                            if cell.incoming > 0 {
                                Text(verbatim: "Vào \(LedgerFormat.displayPlainAmount(cell.incoming))")
                                    .font(AppFont.label)
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? LedgerColors.onAccent : LedgerColors.moneyIn)
                            }
                            if cell.hasGap {
                                Text("Có thể thiếu giao dịch")
                                    .font(AppFont.label)
                                    .foregroundStyle(isSelected ? LedgerColors.onAccent : LedgerColors.secondaryText)
                            } else if cell.outgoing == 0 && cell.incoming == 0 {
                                Text(cell.itemCount == 0 ? "Không có giao dịch" : "Không tính vào thu chi")
                                    .font(AppFont.label)
                                    .foregroundStyle(isSelected ? LedgerColors.onAccent.opacity(0.85) : LedgerColors.secondaryText)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, isSelected ? 12 : 0)
                        .padding(.vertical, 10)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(LedgerColors.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityLabel(dayAccessibilityLabel(cell))
                    .padding(.top, index == 0 ? 10 : 0)

                    if index < activeDays.count - 1 {
                        Rectangle()
                            .fill(LedgerColors.separator)
                            .frame(height: 0.5)
                    }
                }
            }
        }
    }

    private struct CellAmount {
        let text: String
        let isOutgoing: Bool
    }

    private func cellAmount(_ cell: CalendarDayCell) -> CellAmount? {
        guard cell.isInMonth, !cell.isFuture else { return nil }
        if cell.outgoing > 0 {
            let sign = cell.date == selectedDay && !LedgerFormat.hidesAmounts ? "−" : ""
            return CellAmount(text: sign + LedgerFormat.shortAmount(cell.outgoing), isOutgoing: true)
        }
        if cell.incoming > 0 {
            return CellAmount(text: LedgerFormat.shortAmount(cell.incoming, plus: true), isOutgoing: false)
        }
        return nil
    }

    private func dayNumberColor(cell: CalendarDayCell, isSelected: Bool) -> Color {
        if isSelected {
            return LedgerColors.onAccent
        }
        if !cell.isSelectable {
            return LedgerColors.mutedDay
        }
        if cell.isSunday {
            return LedgerColors.moneyOut
        }
        return .primary
    }

    private func amountColor(amount: CellAmount?, isSelected: Bool) -> Color {
        guard let amount else { return .clear }
        if isSelected {
            return LedgerColors.onAccent
        }
        return amount.isOutgoing ? LedgerColors.moneyOut : LedgerColors.moneyIn
    }

    private func dayAccessibilityLabel(_ cell: CalendarDayCell) -> String {
        let dateLabel = "\(LedgerFormat.weekdayName(cell.date, calendar: calendar)), ngày \(LedgerFormat.shortDate(cell.date, calendar: calendar))"
        var parts = [dateLabel]
        if cell.isToday {
            parts.append("hôm nay")
        }
        if cell.outgoing > 0 {
            parts.append("tiền ra \(LedgerFormat.displayAmount(cell.outgoing))")
        }
        if cell.incoming > 0 {
            parts.append("tiền vào \(LedgerFormat.displayAmount(cell.incoming))")
        }
        if cell.hasGap {
            parts.append("có thể thiếu giao dịch")
        } else if cell.outgoing == 0 && cell.incoming == 0 {
            parts.append(cell.itemCount == 0 ? "không có giao dịch" : "không tính vào thu chi")
        }
        return LedgerFormat.spoken(parts.joined(separator: ", "))
    }

    private func futureDayAccessibilityLabel(_ cell: CalendarDayCell) -> String {
        "Ngày \(LedgerFormat.shortDate(cell.date, calendar: calendar)), chưa đến"
    }
}
