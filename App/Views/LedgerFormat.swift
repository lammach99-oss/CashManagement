import CashCore
import Foundation
import SwiftUI

enum LedgerColors {
    static let accent = Color("AccentColor")
    // White on the dark-mode accent is unreadable; this is white in light mode, black in dark mode.
    static let onAccent = Color(uiColor: .systemBackground)
    static let moneyIn = Color("MoneyIn")
    static let attention = Color("Attention")

    static let canvas = Color("Canvas")
    static let surface = Color("Surface")
    static let pocket = Color("Pocket")
    static let pocketStitch = Color("PocketStitch")
    static let pocketSecondary = Color("PocketSecondary")
    static let pocketMoneyIn = Color("PocketMoneyIn")
    static let segmentTrack = Color("SegmentTrack")
    /// Main button: dark in light mode, light in dark mode. Pair with `onAccent`.
    static let action = Color("Action")

    static let onPocket = Color.white
    static let onNote = Color.white
    static let noteShadow = Color.black.opacity(0.22)
    static let pocketShadow = Color.black.opacity(0.35)
    static let destructive = Color(uiColor: .systemRed)
    static let neutralBadgeFill = Color.primary.opacity(0.08)

    static let noteCount = 8

    static func note(_ index: Int) -> Color {
        let normalized = ((index % noteCount) + noteCount) % noteCount
        return Color("Note\(normalized)")
    }
}

enum WalletTypography {
    static func amount(_ style: Font.TextStyle) -> Font {
        Font.system(style, design: .serif).weight(.semibold)
    }
}

enum LedgerFormat {
    static let locale = Locale(identifier: "vi_VN")
    private static let minusSign = "\u{2212}"
    private static let currencySuffix = "\u{00A0}₫"

    // Computed fresh so time-zone changes are never stale.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone.current
        return calendar
    }

    static func plainAmount(_ value: Int64) -> String {
        value.formatted(.number.locale(locale))
    }

    static func unsignedAmount(_ value: Int64) -> String {
        plainAmount(value) + currencySuffix
    }

    static func entryAmount(_ value: Int64, mode: EntryMode) -> String {
        let formatted = unsignedAmount(value)
        switch mode {
        case .set: return formatted
        case .add: return "+" + formatted
        case .subtract: return minusSign + formatted
        }
    }

    static func signedAmount(_ value: Int64, direction: Direction) -> String {
        let sign = direction == .incoming ? "+" : minusSign
        let formatted = value.magnitude.formatted(.number.locale(locale))
        return sign + formatted + currencySuffix
    }

    static func balanceAmount(_ value: Int64) -> String {
        if value < 0 {
            return minusSign + value.magnitude.formatted(.number.locale(locale)) + currencySuffix
        }
        return value.formatted(.number.locale(locale)) + currencySuffix
    }

    static func monthTitle(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.month, .year], from: date)
        let month = components.month ?? 1
        let year = components.year ?? 0
        return "Tháng \(month), \(year)"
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
