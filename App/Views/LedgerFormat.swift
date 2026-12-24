import CashCore
import Foundation
import SwiftUI
import UIKit

enum LedgerColors {
    static let accent = Color("AccentColor")
    static let onAccent = Color("Canvas")
    static let moneyIn = Color("MoneyIn")
    static let moneyOut = Color("MoneyOut")
    static let attention = Color("Attention")
    static let chartIn = Color("ChartIn")
    static let chartOut = Color("ChartOut")
    static let goldBuy = Color("GoldBuy")
    static let goldSell = Color("GoldSell")

    static let canvas = Color("Canvas")
    static let surface = Color("Surface")
    static let pocket = Color("Pocket")
    static let pocketStitch = Color("PocketStitch")
    static let pocketSecondary = Color("PocketSecondary")
    static let pocketMoneyIn = Color("PocketMoneyIn")
    static let pocketMoneyOut = Color("PocketMoneyOut")
    static let segmentTrack = Color("SegmentTrack")
    /// Main button: near black in light mode, white in dark mode. Pair with `onAccent`.
    static let action = Color("Action")

    static let secondaryText = adaptive(
        light: rgb(0x6B, 0x6B, 0x70),
        dark: rgb(0xA1, 0xA1, 0xA6)
    )
    static let separator = adaptive(
        light: UIColor(white: 0, alpha: 0.12),
        dark: UIColor(white: 1, alpha: 0.18)
    )
    static let controlFill = adaptive(
        light: rgb(0xF2, 0xF2, 0xF4),
        dark: rgb(0x1C, 0x1C, 0x1E)
    )
    static let mutedDay = adaptive(
        light: rgb(0xAE, 0xAE, 0xB2),
        dark: rgb(0x54, 0x54, 0x58)
    )

    static let onPocket = Color("AccentColor")
    static let onNote = Color.white
    static let noteShadow = Color.black.opacity(0.20)
    static let pocketShadow = Color.clear
    static let destructive = Color("MoneyOut")
    static let expressionText = secondaryText
    static let categoryNeutralBar = secondaryText

    static let noteCount = 8

    static func note(_ index: Int) -> Color {
        let normalized = ((index % noteCount) + noteCount) % noteCount
        return Color("Note\(normalized)")
    }

    static func categoryBar(_ index: Int) -> Color {
        index.isMultiple(of: 2) ? secondaryText : accent
    }

    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> UIColor {
        UIColor(red: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1)
    }

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

enum WalletTypography {
    static func amount(_ style: Font.TextStyle) -> Font {
        Font.system(style, design: .default).weight(.semibold)
    }
}

/// Text styles in the app (points at the default setting; all follow Dynamic Type).
enum AppFont {
    static let hero = Font.system(.largeTitle, design: .default).weight(.semibold)       // 34, one per screen
    static let screenTitle = Font.system(.title, design: .default).weight(.bold)         // 28
    static let subtotal = Font.system(.title2, design: .default).weight(.semibold)       // 22
    static let heading = Font.system(.title3, design: .default).weight(.semibold)        // 20
    static let key = Font.system(.title2, design: .default).weight(.regular)             // 22, number pad
    static let sectionHeading = Font.system(.headline, design: .default).weight(.semibold) // 17
    static let cardAmount = Font.system(.headline, design: .default).weight(.semibold)   // 17
    static let segment = Font.system(.subheadline, design: .default).weight(.medium)     // 15
    static let strong = Font.system(.callout, design: .default).weight(.semibold)        // 16
    static let rowTitle = Font.system(.callout, design: .default).weight(.medium)        // 16
    static let body = Font.callout                                                       // 16
    static let table = Font.subheadline                                                  // 15
    static let tableStrong = Font.subheadline.weight(.medium)                            // 15
    static let label = Font.footnote                                                     // 13
    static let labelMedium = Font.footnote.weight(.medium)                               // 13
    static let labelStrong = Font.footnote.weight(.semibold)                             // 13
    static let caption = Font.caption                                                    // 12
    static let captionStrong = Font.caption.weight(.semibold)                            // 12
    static let axis = Font.caption2                                                      // 11

    /// Large navigation titles: 28 bold in system San Francisco.
    @MainActor static func applyNavigationTitle() {
        let title = UIFont.systemFont(ofSize: 28, weight: .bold)
        UINavigationBar.appearance().largeTitleTextAttributes = [
            .font: UIFontMetrics(forTextStyle: .title1).scaledFont(for: title)
        ]
    }
}

enum LedgerFormat {
    static let locale = Locale(identifier: "vi_VN")
    static let maskedAmount = "\u{2022}\u{2022}\u{2022}"
    static let maskedAmountSpoken = "đã ẩn số tiền"
    static let hiddenRawNoticeText = "Nội dung gốc đã ẩn"
    private static let minusSign = "\u{2212}"
    private static let currencySuffix = "\u{00A0}₫"

    static var hidesAmounts: Bool {
        #if DEBUG
        if let screen = DemoScreen.current {
            return screen.hidesAmounts
        }
        #endif
        return Privacy.shared.hidesAmounts
    }

    static func spoken(_ text: String) -> String {
        text.replacingOccurrences(of: maskedAmount, with: maskedAmountSpoken)
    }

    // Computed fresh so time-zone changes are never stale.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone.current
        return calendar
    }

    /// GoldDay timestamps represent start of day in Vietnam time.
    static var vietnamCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")
            ?? TimeZone(secondsFromGMT: 7 * 3600)
            ?? TimeZone.current
        return calendar
    }

    static func plainAmount(_ value: Int64) -> String {
        value.formatted(.number.locale(locale))
    }

    static func displayPlainAmount(_ value: Int64) -> String {
        if hidesAmounts { return maskedAmount }
        return plainAmount(value)
    }

    static func unsignedAmount(_ value: Int64) -> String {
        plainAmount(value) + currencySuffix
    }

    static func displayAmount(_ value: Int64) -> String {
        if hidesAmounts { return maskedAmount }
        return unsignedAmount(value)
    }

    static func displayQuantity(_ value: Decimal) -> String {
        if hidesAmounts { return maskedAmount }
        return Quantity.text(value)
    }

    static func displayQuantity(_ value: Decimal, unit: String) -> String {
        if hidesAmounts { return maskedAmount }
        return "\(Quantity.text(value)) \(unit)"
    }

    static func entryAmount(_ value: Int64, mode: EntryMode) -> String {
        let formatted = unsignedAmount(value)
        switch mode {
        case .set: return formatted
        case .add: return "+" + formatted
        case .subtract: return minusSign + formatted
        }
    }

    static func signedAmount(_ value: Int64, direction: Direction, masked: Bool = true) -> String {
        if masked && hidesAmounts { return maskedAmount }
        let sign = direction == .incoming ? "+" : minusSign
        let formatted = value.magnitude.formatted(.number.locale(locale))
        return sign + formatted + currencySuffix
    }

    static func signedPlainAmount(_ value: Int64, direction: Direction, masked: Bool = true) -> String {
        if masked && hidesAmounts { return maskedAmount }
        let sign = direction == .incoming ? "+" : minusSign
        let formatted = value.magnitude.formatted(.number.locale(locale))
        return sign + formatted
    }

    static func balanceAmount(_ value: Int64) -> String {
        if hidesAmounts { return maskedAmount }
        if value < 0 {
            return minusSign + value.magnitude.formatted(.number.locale(locale)) + currencySuffix
        }
        return value.formatted(.number.locale(locale)) + currencySuffix
    }

    static func netAmount(_ value: Int64, masked: Bool = true) -> String {
        if masked && hidesAmounts { return maskedAmount }
        if value > 0 {
            return "+" + value.formatted(.number.locale(locale)) + currencySuffix
        }
        if value < 0 {
            return minusSign + value.magnitude.formatted(.number.locale(locale)) + currencySuffix
        }
        return "0" + currencySuffix
    }

    static func netPlainAmount(_ value: Int64, masked: Bool = true, showPlus: Bool = false) -> String {
        if masked && hidesAmounts { return maskedAmount }
        if value > 0 {
            let formatted = value.formatted(.number.locale(locale))
            return showPlus ? "+" + formatted : formatted
        }
        if value < 0 {
            return minusSign + value.magnitude.formatted(.number.locale(locale))
        }
        return "0"
    }

    static func shortAmount(_ value: Int64, plus: Bool = false, masked: Bool = true) -> String {
        if masked && hidesAmounts { return maskedAmount }
        let formatted = ShortAmount.format(value)
        return plus ? "+" + formatted : formatted
    }

    static func weekdayName(_ date: Date, calendar: Calendar) -> String {
        vietnameseWeekday(calendar.component(.weekday, from: date))
    }

    static func shortAxisAmount(_ value: Double, masked: Bool = true) -> String {
        if masked && hidesAmounts { return maskedAmount }
        let amount = abs(value)
        if amount < 1 { return "0" }
        let units: [(threshold: Double, suffix: String)] = [
            (1_000_000_000, "Tỷ"),
            (1_000_000, "Tr"),
            (1_000, "N")
        ]
        for (index, unit) in units.enumerated() {
            if amount >= unit.threshold {
                let scaled = (amount / unit.threshold * 10).rounded() / 10
                if scaled >= 1_000, index > 0 {
                    let larger = units[index - 1]
                    let promoted = (amount / larger.threshold * 10).rounded() / 10
                    return "\(axisNumber(promoted)) \(larger.suffix)"
                }
                return "\(axisNumber(scaled)) \(unit.suffix)"
            }
        }
        return Int64(amount.rounded()).formatted(.number.locale(locale))
    }

    private static func axisNumber(_ value: Double) -> String {
        value.formatted(.number.locale(locale).precision(.fractionLength(0...1)))
    }

    static func monthTitle(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.month, .year], from: date)
        let month = components.month ?? 1
        let year = components.year ?? 0
        return "Tháng \(month), \(year)"
    }

    static func periodTitle(_ start: Date, period: ReportPeriod, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.month, .year], from: start)
        let month = components.month ?? 1
        let year = components.year ?? 0
        switch period {
        case .month:
            return "Tháng \(month), \(year)"
        case .quarter:
            let quarter = (month - 1) / 3 + 1
            return "Quý \(quarter), \(year)"
        case .year:
            return "Năm \(year)"
        }
    }

    static func spendingComparison(
        outgoing: Int64,
        previousOutgoing: Int64,
        previousStart: Date,
        currentStart: Date,
        period: ReportPeriod,
        isRunningPeriod: Bool,
        calendar: Calendar
    ) -> String {
        let previousName = previousPeriodName(
            previousStart,
            relativeTo: currentStart,
            period: period,
            calendar: calendar
        )
        let suffix = isRunningPeriod ? ", tính đến hôm nay." : "."
        if outgoing > previousOutgoing {
            let diff = outgoing - previousOutgoing
            return "Chi nhiều hơn \(previousName) là \(displayAmount(diff))\(suffix)"
        }
        if outgoing < previousOutgoing {
            let diff = previousOutgoing - outgoing
            return "Chi ít hơn \(previousName) là \(displayAmount(diff))\(suffix)"
        }
        return "Chi bằng \(previousName)\(suffix)"
    }

    private static func previousPeriodName(
        _ previousStart: Date,
        relativeTo currentStart: Date,
        period: ReportPeriod,
        calendar: Calendar
    ) -> String {
        let prev = calendar.dateComponents([.month, .year], from: previousStart)
        let currentYear = calendar.component(.year, from: currentStart)
        let month = prev.month ?? 1
        let year = prev.year ?? currentYear
        switch period {
        case .month:
            return year == currentYear ? "tháng \(month)" : "tháng \(month), \(year)"
        case .quarter:
            let quarter = (month - 1) / 3 + 1
            return year == currentYear ? "quý \(quarter)" : "quý \(quarter), \(year)"
        case .year:
            return "năm \(year)"
        }
    }

    static func bucketAxisLabel(_ bucket: ReportBucket, period: ReportPeriod, calendar: Calendar) -> String {
        switch period {
        case .month:
            let range = bucketDayRange(bucket, calendar: calendar)
            return range.start == range.end ? "\(range.start)" : "\(range.start)\u{2013}\(range.end)"
        case .quarter, .year:
            let month = calendar.component(.month, from: bucket.start)
            return "T\(month)"
        }
    }

    static func bucketRowName(_ bucket: ReportBucket, period: ReportPeriod, calendar: Calendar) -> String {
        switch period {
        case .month:
            let range = bucketDayRange(bucket, calendar: calendar)
            return range.start == range.end
                ? "Ngày \(range.start)"
                : "Ngày \(range.start)\u{2013}\(range.end)"
        case .quarter, .year:
            let month = calendar.component(.month, from: bucket.start)
            return "Tháng \(month)"
        }
    }

    static func bucketAccessibilityLabel(_ bucket: ReportBucket, period: ReportPeriod, calendar: Calendar) -> String {
        let title: String
        switch period {
        case .month:
            let range = bucketDayRange(bucket, calendar: calendar)
            title = range.start == range.end
                ? "Ngày \(range.start)"
                : "Ngày \(range.start) đến \(range.end)"
        case .quarter, .year:
            let month = calendar.component(.month, from: bucket.start)
            title = "Tháng \(month)"
        }
        let incomingText = hidesAmounts ? maskedAmountSpoken : unsignedAmount(bucket.incoming)
        let outgoingText = hidesAmounts ? maskedAmountSpoken : unsignedAmount(bucket.outgoing)
        return "\(title), tiền vào \(incomingText), tiền ra \(outgoingText)"
    }

    private static func bucketDayRange(_ bucket: ReportBucket, calendar: Calendar) -> (start: Int, end: Int) {
        let startDay = calendar.component(.day, from: bucket.start)
        let lastIncluded = calendar.date(byAdding: .day, value: -1, to: bucket.end) ?? bucket.start
        let endDay = max(startDay, calendar.component(.day, from: lastIncluded))
        return (startDay, endDay)
    }

    static func shortDate(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.day, .month], from: date)
        let day = components.day ?? 1
        let month = components.month ?? 1
        return "\(day) tháng \(month)"
    }

    static func dayMonth(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.day, .month], from: date)
        let day = components.day ?? 1
        let month = components.month ?? 1
        return String(format: "%02d/%02d", day, month)
    }

    static func dayMonthYear(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.day, .month, .year], from: date)
        let day = components.day ?? 1
        let month = components.month ?? 1
        let year = components.year ?? 0
        return String(format: "%02d/%02d/%04d", day, month, year)
    }

    /// Gold prices carry a day but no time; their date is midnight in Vietnam.
    private static func isDayOnly(_ date: Date) -> Bool {
        vietnamCalendar.startOfDay(for: date) == date
    }

    static func priceUpdated(_ date: Date, now: Date, calendar: Calendar) -> String {
        guard isDayOnly(date) else { return lastSyncDateTime(date, now: now, calendar: calendar) }
        return vietnamCalendar.isDate(date, inSameDayAs: now)
            ? "hôm nay" : "ngày \(dayMonth(date, calendar: vietnamCalendar))"
    }

    static func priceDateTag(_ date: Date, now: Date, calendar: Calendar) -> String {
        if isDayOnly(date) {
            return "Giá \(priceUpdated(date, now: now, calendar: calendar))"
        }
        if calendar.isDate(date, inSameDayAs: now) {
            return "Giá \(time(date, calendar: calendar))"
        }
        return "Giá ngày \(dayMonth(date, calendar: calendar))"
    }

    static func priceDateSpoken(_ date: Date, now: Date, calendar: Calendar) -> String {
        if isDayOnly(date) {
            return "giá \(priceUpdated(date, now: now, calendar: calendar))"
        }
        if calendar.isDate(date, inSameDayAs: now) {
            return "giá lúc \(time(date, calendar: calendar))"
        }
        return "giá ngày \(shortDate(date, calendar: calendar))"
    }

    static func signedPlainDelta(_ delta: Int64?) -> String {
        guard let delta, delta != 0 else { return "\u{2013}" }
        let formatted = delta.magnitude.formatted(.number.locale(locale))
        return delta > 0 ? "+\(formatted)" : minusSign + formatted
    }

    static func goldKindName(_ kind: GoldKind) -> String {
        switch kind {
        case .sjc: return "SJC"
        case .ring: return "Nhẫn 9999"
        }
    }

    static func goldPriceSource(_ position: GoldPosition, now: Date) -> String? {
        let calendar = Prices.calendar
        guard let quote = position.quote,
              quote.kind != position.kind || !calendar.isDate(quote.price.day, inSameDayAs: now) else { return nil }
        let date = calendar.isDate(quote.price.day, equalTo: now, toGranularity: .year)
            ? dayMonth(quote.price.day, calendar: calendar) : dayMonthYear(quote.price.day, calendar: calendar)
        return "Theo giá \(goldKindName(quote.kind)) ngày \(date)"
    }

    static func goldBuyPerChiLine(kind: GoldKind, pricePerChi: Int64) -> String {
        "\(goldKindName(kind)) mua vào \(unsignedAmount(pricePerChi))/chỉ"
    }

    static func goldDayAccessibilityLabel(_ day: GoldDay, delta: Int64? = nil, calendar: Calendar) -> String {
        var result = "Ngày \(shortDate(day.day, calendar: calendar)) năm \(calendar.component(.year, from: day.day)), mua vào \(unsignedAmount(day.buy)), bán ra \(unsignedAmount(day.sell)) mỗi lượng"
        if let delta {
            if delta > 0 {
                result += ", tăng \(unsignedAmount(delta))"
            } else if delta < 0 {
                result += ", giảm \(unsignedAmount(Int64(clamping: delta.magnitude)))"
            } else {
                result += ", không đổi"
            }
        }
        return result
    }

    static func lastSyncDateTime(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return "hôm nay lúc \(time(date, calendar: calendar))"
        }
        let todayStart = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "hôm qua lúc \(time(date, calendar: calendar))"
        }
        return detailDateTime(date, calendar: calendar)
    }

    static func backupStatusDate(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return "hôm nay, \(time(date, calendar: calendar))"
        }
        let todayStart = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "hôm qua, \(time(date, calendar: calendar))"
        }
        return "\(dayMonthYear(date, calendar: calendar)), \(time(date, calendar: calendar))"
    }

    static func backupCopyDate(_ date: Date, now: Date, calendar: Calendar) -> String {
        let status = backupStatusDate(date, now: now, calendar: calendar)
        guard let first = status.first else { return status }
        return first.uppercased() + status.dropFirst()
    }

    static func byteSize(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes)), countStyle: .file)
    }

    static func dayHeader(_ day: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(day, inSameDayAs: now) {
            return "Hôm nay"
        }
        let todayStart = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: todayStart),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return "Hôm qua"
        }
        let components = calendar.dateComponents([.weekday, .day, .month, .year], from: day)
        let nowYear = calendar.component(.year, from: now)
        let weekday = vietnameseWeekday(components.weekday ?? 1)
        let dayNumber = components.day ?? 1
        let monthNumber = components.month ?? 1
        let yearNumber = components.year ?? nowYear
        if yearNumber == nowYear {
            return "\(weekday), \(dayNumber) tháng \(monthNumber)"
        }
        return "\(weekday), \(dayNumber) tháng \(monthNumber), \(yearNumber)"
    }

    static func time(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        return String(format: "%02d:%02d", hour, minute)
    }

    static func detailDateTime(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.day, .month, .year], from: date)
        let dayNumber = components.day ?? 1
        let monthNumber = components.month ?? 1
        let yearNumber = components.year ?? 0
        return "\(dayNumber) tháng \(monthNumber), \(yearNumber) lúc \(time(date, calendar: calendar))"
    }

    static func exclusionFooter(reviewCount: Int, duplicateCount: Int) -> String? {
        switch (reviewCount > 0, duplicateCount > 0) {
        case (true, true):
            return "Chưa tính \(reviewCount) thông báo cần xem lại và \(duplicateCount) giao dịch có thể trùng."
        case (true, false):
            return "Chưa tính \(reviewCount) thông báo cần xem lại."
        case (false, true):
            return "Chưa tính \(duplicateCount) giao dịch có thể trùng."
        case (false, false):
            return nil
        }
    }

    static func normalizeForSearch(_ text: String) -> String {
        // Unicode diacritic folding keeps Vietnamese 'đ', so fold it explicitly.
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            .replacingOccurrences(of: "đ", with: "d")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func searchDigits(from query: String) -> String? {
        var digits = ""
        for scalar in query.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                digits.unicodeScalars.append(scalar)
            } else if scalar == "." || scalar == "," || scalar == " " || scalar == "\u{00A0}"
                || scalar == "₫" || scalar == "+" || scalar == "-" || scalar == "\u{2212}" {
                continue
            } else {
                return nil
            }
        }
        return digits.isEmpty ? nil : digits
    }

    private static func vietnameseWeekday(_ weekday: Int) -> String {
        switch weekday {
        case 1: return "Chủ Nhật"
        case 2: return "Thứ Hai"
        case 3: return "Thứ Ba"
        case 4: return "Thứ Tư"
        case 5: return "Thứ Năm"
        case 6: return "Thứ Sáu"
        case 7: return "Thứ Bảy"
        default: return ""
        }
    }
}
