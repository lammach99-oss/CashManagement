import CashCore
import Foundation
import SwiftUI

enum CreditFormat {
    static let reminderDayOptions: [Int] = [7, 5, 3, 1, 0]

    static func warningButton(_ pendingWarnings: [EntryWarning]) -> String {
        if pendingWarnings.count == 1, case .notEnough = pendingWarnings[0] {
            return "Lưu và đưa thẻ về 0\u{00A0}₫"
        }
        return "Vẫn lưu"
    }

    static func warningMessage(_ pendingWarnings: [EntryWarning], now: Date, hidden: Bool = LedgerFormat.hidesAmounts) -> String {
        let calendar = LedgerFormat.calendar
        return pendingWarnings.map { warning in
            switch warning {
            case .possibleDuplicate(let notice):
                let timeText = LedgerFormat.lastSyncDateTime(
                    notice.receivedAt,
                    now: now,
                    calendar: calendar
                )
                let amount = hidden ? LedgerFormat.maskedAmount : notice.amount.map(LedgerFormat.unsignedAmount) ?? ""
                let memo = notice.singleLineMemo(hidingAmounts: hidden) ?? notice.sourceName
                let summary = "Giao dịch tương tự: \(amount), \(memo), \(timeText)."
                let effect = notice.possibleDuplicate
                    ? "Khi lưu, giao dịch trên sẽ không được tính vào tổng. Nếu là hai khoản khác nhau, hãy mở giao dịch đó và chọn “Tính giao dịch này”."
                    : "Khi lưu, cả hai giao dịch đều được tính vào tổng."
                return LedgerFormat.spoken(summary + " " + effect)
            case .notEnough(let card, let balance):
                let amount = hidden ? LedgerFormat.maskedAmountSpoken : LedgerFormat.unsignedAmount(balance)
                return "Thẻ \(card) chỉ còn \(amount). Lưu và đưa thẻ về 0\u{00A0}₫?"
            }
        }.joined(separator: "\n")
    }

    static func kindTitle(_ kind: CreditKind) -> String {
        switch kind {
        case .card: return "Thẻ tín dụng, ví trả sau"
        case .loan: return "Khoản vay"
        case .lent: return "Cho vay"
        }
    }

    static func kindShortTitle(_ kind: CreditKind) -> String {
        switch kind {
        case .card: return "Thẻ tín dụng"
        case .loan: return "Khoản vay"
        case .lent: return "Cho vay"
        }
    }

    static func kindSymbol(_ kind: CreditKind) -> String {
        switch kind {
        case .card: return "creditcard"
        case .loan: return "banknote"
        case .lent: return "person.2"
        }
    }

    static func actionVerb(for kind: CreditKind) -> String {
        kind == .lent ? "Đã thu" : "Đã trả"
    }

    static func paymentButtonTitle(for kind: CreditKind) -> String {
        kind == .lent ? "Thu nợ" : "Trả nợ"
    }

    static func addMoreButtonTitle(for kind: CreditKind) -> String? {
        switch kind {
        case .card: return nil
        case .loan: return "Vay thêm"
        case .lent: return "Cho vay thêm"
        }
    }

    static func settleButtonTitle(for kind: CreditKind) -> String {
        kind == .lent ? "Đánh dấu kỳ này đã thu" : "Đánh dấu kỳ này đã trả"
    }

    static func dueLabel(for kind: CreditKind) -> String {
        kind == .lent ? "Cần thu" : "Cần trả"
    }

    static func transferCaption(for snapshot: NoticeSnapshot) -> String? {
        guard let transfer = snapshot.transfer else { return nil }
        if let creditName = snapshot.creditName, !creditName.isEmpty {
            return "\(transfer.rawValue), \(creditName)"
        }
        return transfer.rawValue
    }

    static func dayChipTitle(_ days: Int) -> String {
        days == 0 ? "Đúng ngày" : "\(days) ngày"
    }

    static func dayChipSpoken(_ days: Int) -> String {
        days == 0 ? "đúng ngày đến hạn" : "trước \(days) ngày"
    }

    static func remindersSummary(daysBefore: Set<Int>, hour: Int, minute: Int) -> String {
        let ordered = reminderDayOptions.filter { daysBefore.contains($0) }
        let timeText = String(format: "%02d:%02d", hour, minute)
        if ordered.isEmpty {
            return "Lúc \(timeText)"
        }
        let daysText = ordered.map { $0 == 0 ? "đúng ngày" : "trước \($0) ngày" }.joined(separator: ", ")
        return "\(daysText.prefix(1).uppercased())\(daysText.dropFirst()), \(timeText)"
    }

    struct StateDisplay: Equatable {
        let text: String
        let spoken: String
        let isUrgent: Bool
        let isOverdue: Bool
        let symbol: String?
    }

    static func stateDisplay(for credit: CreditSnapshot, calendar: Calendar) -> StateDisplay {
        let isLent = credit.kind == .lent
        if credit.isDone {
            let doneText = isLent ? "Đã thu hết" : "Đã trả hết"
            return StateDisplay(
                text: doneText,
                spoken: doneText,
                isUrgent: false,
                isOverdue: false,
                symbol: "checkmark.circle"
            )
        }

        let duePrefix = isLent ? "Hẹn" : "Hạn"
        switch credit.status.state {
        case .toPay(_, let daysLeft):
            if daysLeft < 0 {
                let overdue = -daysLeft
                let text = isLent ? "Quá hẹn \(overdue) ngày" : "Quá hạn \(overdue) ngày"
                return StateDisplay(
                    text: text,
                    spoken: text,
                    isUrgent: true,
                    isOverdue: true,
                    symbol: "exclamationmark.circle"
                )
            }
            if let due = credit.status.due {
                let dateShort = LedgerFormat.dayMonth(due, calendar: calendar)
                let dateSpoken = LedgerFormat.shortDate(due, calendar: calendar)
                if daysLeft == 0 {
                    return StateDisplay(
                        text: "\(duePrefix) \(dateShort), hôm nay",
                        spoken: "\(duePrefix) \(dateSpoken), hôm nay",
                        isUrgent: true,
                        isOverdue: false,
                        symbol: nil
                    )
                }
                if daysLeft == 1 {
                    return StateDisplay(
                        text: "\(duePrefix) \(dateShort), ngày mai",
                        spoken: "\(duePrefix) \(dateSpoken), ngày mai",
                        isUrgent: false,
                        isOverdue: false,
                        symbol: nil
                    )
                }
                return StateDisplay(
                    text: "\(duePrefix) \(dateShort), còn \(daysLeft) ngày",
                    spoken: "\(duePrefix) \(dateSpoken), còn \(daysLeft) ngày",
                    isUrgent: false,
                    isOverdue: false,
                    symbol: nil
                )
            }
            return StateDisplay(
                text: "Không hẹn ngày",
                spoken: "Không hẹn ngày",
                isUrgent: false,
                isOverdue: false,
                symbol: nil
            )

        case .nothingDue(let daysLeft):
            if let due = credit.status.due {
                let dateShort = LedgerFormat.dayMonth(due, calendar: calendar)
                let dateSpoken = LedgerFormat.shortDate(due, calendar: calendar)
                if daysLeft < 0 {
                    return StateDisplay(
                        text: "Kỳ này chưa phát sinh",
                        spoken: "Kỳ này chưa phát sinh",
                        isUrgent: false,
                        isOverdue: false,
                        symbol: nil
                    )
                }
                if daysLeft == 0 {
                    return StateDisplay(
                        text: "\(duePrefix) \(dateShort), hôm nay",
                        spoken: "\(duePrefix) \(dateSpoken), hôm nay",
                        isUrgent: false,
                        isOverdue: false,
                        symbol: nil
                    )
                }
                return StateDisplay(
                    text: "\(duePrefix) \(dateShort), còn \(daysLeft) ngày",
                    spoken: "\(duePrefix) \(dateSpoken), còn \(daysLeft) ngày",
                    isUrgent: false,
                    isOverdue: false,
                    symbol: nil
                )
            }
            return StateDisplay(
                text: "Không hẹn ngày",
                spoken: "Không hẹn ngày",
                isUrgent: false,
                isOverdue: false,
                symbol: nil
            )

        case .settled:
            let base = isLent ? "Đã thu kỳ này" : "Đã trả kỳ này"
            if let nextDue = credit.status.nextDue {
                let nextShort = LedgerFormat.dayMonth(nextDue, calendar: calendar)
                let nextSpoken = LedgerFormat.shortDate(nextDue, calendar: calendar)
                return StateDisplay(
                    text: "\(base), kỳ tới \(nextShort)",
                    spoken: "\(base), kỳ tới \(nextSpoken)",
                    isUrgent: false,
                    isOverdue: false,
                    symbol: "checkmark.circle"
                )
            }
            return StateDisplay(
                text: base,
                spoken: base,
                isUrgent: false,
                isOverdue: false,
                symbol: "checkmark.circle"
            )

        case .notYet:
            if let nextDue = credit.status.nextDue {
                let nextShort = LedgerFormat.dayMonth(nextDue, calendar: calendar)
                let nextSpoken = LedgerFormat.shortDate(nextDue, calendar: calendar)
                return StateDisplay(
                    text: "Kỳ tới \(nextShort)",
                    spoken: "Kỳ tới \(nextSpoken)",
                    isUrgent: false,
                    isOverdue: false,
                    symbol: nil
                )
            }
            return StateDisplay(
                text: "Chưa đến kỳ",
                spoken: "Chưa đến kỳ",
                isUrgent: false,
                isOverdue: false,
                symbol: nil
            )

        case .open:
            return StateDisplay(
                text: "Không hẹn ngày",
                spoken: "Không hẹn ngày",
                isUrgent: false,
                isOverdue: false,
                symbol: nil
            )
        }
    }

    static func amountToPayNow(for credit: CreditSnapshot) -> Int64? {
        switch credit.status.state {
        case .toPay(let amount, _):
            return amount
        case .open:
            return max(0, credit.status.owed)
        case .nothingDue, .settled, .notYet:
            return 0
        }
    }

    static func magnitude(_ value: Int64) -> String {
        if LedgerFormat.hidesAmounts { return LedgerFormat.maskedAmount }
        return value.magnitude.formatted(.number.locale(LedgerFormat.locale)) + "\u{00A0}₫"
    }

    static func plainMagnitude(_ value: Int64) -> String {
        if LedgerFormat.hidesAmounts { return LedgerFormat.maskedAmount }
        return value.magnitude.formatted(.number.locale(LedgerFormat.locale))
    }

    static func editableDecimal(_ value: Decimal) -> String {
        var number = value
        return NSDecimalString(&number, LedgerFormat.locale)
    }

    static func owedText(_ owed: Int64) -> String {
        if owed < 0 {
            return "Dư có \(CreditFormat.magnitude(owed))"
        }
        return LedgerFormat.displayAmount(owed)
    }

    static func owedPlainText(_ owed: Int64) -> String {
        if owed < 0 {
            return "Dư có \(CreditFormat.plainMagnitude(owed))"
        }
        return LedgerFormat.displayPlainAmount(owed)
    }

    static func scheduleSummary(_ schedule: CreditSchedule, calendar: Calendar) -> String {
        switch schedule {
        case .none:
            return "Không hẹn ngày"
        case .once(let date):
            return "Ngày \(LedgerFormat.dayMonthYear(date, calendar: calendar))"
        case .monthly(let dueDay, let statementDay):
            if let statementDay {
                return "Sao kê ngày \(statementDay), hạn ngày \(dueDay) hằng tháng"
            }
            return "Ngày \(dueDay) hằng tháng"
        }
    }

    static func decimalText(_ value: Decimal, maxFractionDigits: Int = 2) -> String {
        let formatter = NumberFormatter()
        formatter.locale = LedgerFormat.locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = maxFractionDigits
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSDecimalNumber(decimal: value)) ?? "\(value)"
    }

    /// Parses decimal numbers accepting both Vietnamese comma and dot separators.
    static func parseDecimal(_ raw: String) -> Decimal? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        var dotCount = 0
        for scalar in normalized.unicodeScalars {
            if scalar == "." {
                dotCount += 1
                if dotCount > 1 { return nil }
            } else if scalar.value < 48 || scalar.value > 57 {
                return nil
            }
        }
        guard normalized != "." else { return nil }
        guard let value = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")),
              !value.isNaN,
              value >= 0 else {
            return nil
        }
        return value
    }

    /// Parses a whole-đồng amount from a user text field (supports plain digits or dot/comma/space thousand separators).
    static func parseAmount(_ raw: String, allowZero: Bool = true) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var digits = ""
        for scalar in trimmed.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                digits.unicodeScalars.append(scalar)
            } else if scalar == "." || scalar == "," || scalar == " " || scalar == "\u{00A0}" {
                continue
            } else {
                return nil
            }
        }
        guard !digits.isEmpty else { return nil }
        let stripped = String(digits.drop { $0 == "0" })
        if stripped.isEmpty {
            return allowZero ? 0 : nil
        }
        guard stripped.count <= 12,
              let value = Int64(stripped),
              value <= Portfolio.maximumAmount else {
            return nil
        }
        return value
    }

    static func installmentProblemMessage(_ problem: InstallmentProblem) -> String {
        switch problem {
        case .price:
            return "Giá mua phải từ 1 đến \(LedgerFormat.unsignedAmount(Portfolio.maximumAmount))."
        case .cashPrice:
            return "Giá khi trả thẳng phải từ 1 đến \(LedgerFormat.unsignedAmount(Portfolio.maximumAmount))."
        case .downPayment:
            return "Số tiền trả trước phải nhỏ hơn giá mua."
        case .months:
            return "Số tháng phải từ 1 đến 120."
        case .rate:
            return "Lãi suất mỗi tháng phải từ 0% đến 20%."
        case .fee:
            return "Phí không hợp lệ."
        case .tooLarge:
            return "Tổng số tiền vượt quá giới hạn \(LedgerFormat.unsignedAmount(Portfolio.maximumAmount))."
        }
    }

    static func dateForTime(hour: Int, minute: Int, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: Date())
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: today) ?? today
    }
}

/// Wrapping horizontal layout for chips so they never truncate or overflow at any Dynamic Type size.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            maxRowWidth = max(maxRowWidth, currentX + size.width)
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxWidth, maxRowWidth), height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Reusable reminders settings group: native switch, day chips (7, 5, 3, 1, Đúng ngày), and time picker.
struct CreditRemindersCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @Binding var remindersOn: Bool
    @Binding var daysBefore: Set<Int>
    @Binding var hour: Int
    @Binding var minute: Int
    var isScheduleNone: Bool = false

    private var timeBinding: Binding<Date> {
        let calendar = LedgerFormat.calendar
        return Binding(
            get: { CreditFormat.dateForTime(hour: hour, minute: minute, calendar: calendar) },
            set: { newDate in
                let components = calendar.dateComponents([.hour, .minute], from: newDate)
                hour = components.hour ?? 9
                minute = components.minute ?? 0
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $remindersOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nhắc nhở")
                        .font(AppFont.rowTitle)
                        .foregroundStyle(.primary)
                    Text(isScheduleNone
                         ? "Chọn ngày hẹn để nhận thông báo nhắc."
                         : "Nhắc trên máy, không hiển thị số tiền.")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(LedgerColors.switchOn)
            .disabled(isScheduleNone)

            if remindersOn && !isScheduleNone {
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Nhắc trước")
                        .font(AppFont.label)
                        .foregroundStyle(LedgerColors.secondaryText)

                    ChipFlowLayout(spacing: 8) {
                        ForEach(CreditFormat.reminderDayOptions, id: \.self) { day in
                            let isSelected = daysBefore.contains(day)
                            Button {
                                if isSelected {
                                    if daysBefore.count > 1 {
                                        daysBefore.remove(day)
                                    }
                                } else {
                                    daysBefore.insert(day)
                                }
                            } label: {
                                Text(CreditFormat.dayChipTitle(day))
                                    .font(isSelected ? AppFont.labelStrong : AppFont.label)
                                    .foregroundStyle(isSelected ? LedgerColors.onAccent : .primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .frame(minHeight: 44)
                                    .background(
                                        isSelected ? LedgerColors.accent : LedgerColors.controlFill,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(TactilePressStyle(pressedScale: 0.96, pressedOpacity: 0.88))
                            .accessibilityLabel("Nhắc \(CreditFormat.dayChipSpoken(day))")
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                }

                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Giờ nhắc")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        DatePicker("Giờ nhắc", selection: timeBinding, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.compact)
                            .labelsHidden()
                    }
                } else {
                    HStack(spacing: 12) {
                        Text("Giờ nhắc")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        DatePicker("Giờ nhắc", selection: timeBinding, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.compact)
                            .labelsHidden()
                    }
                    .frame(minHeight: 44)
                }
            }
        }
    }
}

/// Reusable loan spending question group ("Khoản mua này đã ghi vào chi tiêu chưa?").
struct LoanSpendingQuestionCard: View {
    @Binding var paymentsAreSpending: Bool
    @Binding var spendingCategoryID: String?
    let categories: [SpendingCategory]
    let onPickCategory: () -> Void

    private var selectedCategory: SpendingCategory? {
        guard let spendingCategoryID else { return nil }
        return categories.first { $0.id == spendingCategoryID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Khoản mua này đã ghi vào chi tiêu chưa?")
                .font(AppFont.rowTitle)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Tính vào chi tiêu", selection: $paymentsAreSpending) {
                Text("Đã ghi").tag(false)
                Text("Chưa").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(paymentsAreSpending
                 ? "Mỗi lần trả sẽ tính vào chi tiêu của tháng đó."
                 : "Mỗi lần trả là chuyển tiền, không tính lại vào chi tiêu.")
                .font(AppFont.label)
                .foregroundStyle(LedgerColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            if paymentsAreSpending {
                Rectangle()
                    .fill(LedgerColors.separator)
                    .frame(height: 0.5)

                Button(action: onPickCategory) {
                    HStack(spacing: 10) {
                        Text("Danh mục chi tiêu")
                            .font(AppFont.rowTitle)
                            .foregroundStyle(.primary)

                        Spacer(minLength: 8)

                        CategoryIcon(
                            categoryID: selectedCategory?.id,
                            symbol: selectedCategory?.symbol,
                            caption: selectedCategory?.name ?? "Chưa phân loại",
                            placement: .beside,
                            size: 22,
                            captionFont: AppFont.body,
                            captionColor: selectedCategory == nil ? LedgerColors.secondaryText : .primary
                        )

                        Image(systemName: "chevron.right")
                            .symbolVariant(.none)
                            .font(AppFont.caption)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Danh mục chi tiêu: \(selectedCategory?.name ?? "Chưa phân loại")")
                .accessibilityHint("Chạm để chọn danh mục chi tiêu cho các kỳ trả")
            }
        }
    }
}
