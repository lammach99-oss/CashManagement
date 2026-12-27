#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public enum ScreenReading: Equatable, Sendable {
    case debt(owed: Int64, limit: Int64?, toPay: Int64?, due: Date?)
    case payment(amount: Int64, date: Date, reference: String, receiver: String, bank: String?)
    case notices([Notice])
    case balance(amount: Int64)

    public struct Amount: Equatable, Sendable {
        public let label: String?
        public let value: Int64

        public init(label: String?, value: Int64) {
            self.label = label
            self.value = value
        }
    }

    public static func amounts(_ lines: [Line]) -> [Amount] {
        let valid = lines.filter { !$0.box.isEmpty && !$0.text.screenKey.isEmpty }
        // If this total is hidden or unreadable, never offer the comparison or individual funds in its place.
        guard !valid.contains(where: {
            $0.tail(after: "tong tai san hom nay") != nil || $0.tail(after: "tong phai tra") != nil
        }) else { return [] }
        var result = [Amount]()
        let rows = Reader.rows(valid)
        for (rowIndex, row) in rows.enumerated() {
            for (index, line) in row.enumerated() {
                var text = line.text
                var left = row[..<index]
                if let right = row.dropFirst(index + 1).first, right.box.minX - line.box.maxX < 0.05 {
                    if right.text.screenKey.hasPrefix("%") { continue }
                    if right.text.isCurrency { text += " " + right.text }
                }
                if let prefix = left.last, prefix.text.isCurrency, line.box.minX - prefix.box.maxX < 0.05 {
                    text = prefix.text + " " + text
                    left = left.dropLast()
                }
                if let fragment = left.last, line.box.minX - fragment.box.maxX < 0.05,
                   fragment.text.matches(#"^\s*(?:[+−-]?[0-9]+|[−-]|[*•]+)\s*$"#) { continue }
                guard let candidate = text.amountCandidate else { continue }
                var label = candidate.label ?? left.last?.text.amountLabel
                if label == nil {
                    // An intervening row in a different column does not separate a label from its amount.
                    for above in rows[..<rowIndex].reversed() {
                        let column = above.filter { $0.box.maxX > line.box.minX && $0.box.minX < line.box.maxX }
                        guard let prior = column.min(by: {
                            abs($0.box.midX - line.box.midX) < abs($1.box.midX - line.box.midX)
                        }) else { continue }
                        if line.box.minY - prior.box.maxY <= min(0.06, 2 * max(line.box.height, prior.box.height)) {
                            label = prior.text.amountLabel
                        }
                        break
                    }
                }
                if let label, label.screenKey.matches(#"\b(so the|so tai khoan|stk|dien thoai|sdt|phone|card number)\b|^tk$"#) { continue }
                let amount = Amount(label: label, value: candidate.value)
                if !result.contains(amount) { result.append(amount) }
                if result.count == 12 { return result }
            }
        }
        return result
    }

    public struct Notice: Equatable, Sendable {
        public let title: String
        public let body: String
        public let date: Date?
        /// "2 giờ trước" can be almost an hour older than the date computed from it.
        public let slack: TimeInterval

        public init(title: String, body: String, date: Date?, slack: TimeInterval = 0) {
            self.title = title
            self.body = body
            self.date = date
            self.slack = slack
        }

        public var input: BankNotice? {
            date.map { BankNotice(source: .momo, title: title, subtitle: "", body: body, receivedAt: $0) }
        }

        // Preserve hour precision through sync without putting a marker in the user's text.
        fileprivate static let hourPrefix = "hour-"
        public func newID() -> String {
            (slack >= 3600 ? Self.hourPrefix : "") + UUID().uuidString
        }
    }

    public struct Line: Sendable {
        public let text: String
        /// Unit coordinates with the origin at the top left.
        public let box: CGRect

        public init(text: String, box: CGRect) {
            self.text = text
            self.box = box
        }

        /// A cropped receipt still carries its title. Its amount is never a balance.
        public var isReceiptTitle: Bool { tail(after: "giao dich thanh cong") != nil }

        // Generic wallet pages also use “Số dư khả dụng” and “Số dư hiện tại” on their own.
        public var isDebtLabel: Bool {
            ["tong han muc", "hoa don can thanh toan", "ngay den han", "tong phai tra",
             "han muc kha dung", "thanh toan den han"].contains { tail(after: $0) != nil }
        }

        fileprivate func tail(after label: String) -> String? {
            let target = label.filter { $0 != " " }
            let count = target.count
            let value = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            func match(_ value: Substring) -> String? {
                var prefix = ""
                var remainder: Substring?
                for index in value.indices {
                    let letter = value[index]
                    if letter == " " { continue }
                    // Only letters can participate in an edit. Never consume a digit from the value.
                    guard letter.isLetter, prefix.count <= count else { break }
                    prefix.append(letter)
                    guard prefix.count >= count - 1 else { continue }
                    let rest = value[value.index(after: index)...]
                    if let first = rest.first, !first.isNumber, !" :₫đĐ".contains(first),
                       !rest.lowercased().hasPrefix("vnd") { continue }
                    let key = prefix.screenKey
                    if key == target { remainder = rest; break }
                    if count >= 10, key.oneEdit(from: target) { remainder = rest }
                }
                return remainder.map { String($0.drop { $0 == ":" || $0 == " " }) }
            }
            if let tail = match(value[...]) { return tail }
            // A digit or bracketed icon can touch the label. A lone letter needs its own space.
            guard let first = value.first else { return nil }
            let after = value.dropFirst()
            if first.isLetter, after.first != " " { return nil }
            let bracketed = "([【".contains(first) && after.dropFirst().first.map { ")]】".contains($0) } == true
            let rest = after.dropFirst(bracketed ? 2 : 0).drop { $0 == " " }
            guard rest.dropFirst().first != " " else { return nil }
            return match(rest)
        }
    }

    public static func read(_ lines: [Line], capturedAt: Date? = nil, calendar: Calendar = Prices.calendar,
                            now: Date = Date()) -> Self? {
        let reader = Reader(lines: lines.filter { !$0.text.isEmpty && !$0.box.isEmpty }, calendar: calendar)
        return reader.read(capturedAt: capturedAt, now: now)
    }
}

private extension String {
    var screenKey: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
            .replacingOccurrences(of: "đ", with: "d")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // The caller has already bounded the length difference to one letter.
    func oneEdit(from target: String) -> Bool {
        let same = zip(self, target).prefix { $0.0 == $0.1 }.count
        return dropFirst(same + (count >= target.count ? 1 : 0)) ==
            target.dropFirst(same + (count <= target.count ? 1 : 0))
    }

    func matches(_ pattern: String) -> Bool {
        range(of: pattern, options: .regularExpression) != nil
    }

    var isCurrency: Bool { ["₫", "đ", "vnd"].contains(lowercased()) }

    var amountCandidate: ScreenReading.Amount? {
        let text = split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let pattern = #"(?i)(?:^|(?<=[\s:]))(?:VND|[₫đ])? *[0-9][0-9.,]* *(?:VND|[₫đ])? *>?$"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        let token = String(text[range])
        guard token.matches(#"(?i)[.,₫đ]|VND"#), let value = token.money else { return nil }
        let prefix = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        if let last = prefix.last, last.isNumber || "-−–+".contains(last) { return nil }
        let label = prefix.amountLabel
        // Do not salvage a suffix of a phone, card number, or broken digit run.
        guard label != nil || range.lowerBound == text.startIndex else { return nil }
        return .init(label: label, value: value)
    }

    var amountLabel: String? {
        let label = trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":")))
        guard !label.isCurrency, label.contains(where: \.isLetter),
              !label.matches(#"[0-9][.,][0-9]|[0-9]{3,}|[₫%]|[0-9] *[đĐ]"#) else { return nil }
        return label
    }

    var money: Int64? { moneyValue(summary: false) }

    func moneyValue(summary: Bool) -> Int64? {
        var value = screenKey
        if let last = value.last, last == ">" || (summary && !last.isNumber &&
            (last.isSymbol || last.isPunctuation) && !"₫$€£¥.,/%+-−–".contains(last)) {
            value.removeLast()
        }
        value = value.trimmingCharacters(in: .whitespaces)
        for token in ["vnd", "d", "₫"] {
            if value.hasPrefix(token) { value.removeFirst(token.count); break }
            if value.hasSuffix(token) { value.removeLast(token.count); break }
        }
        // Vision reads the zero in "VND 0" as the letter O. Trust that only next to a currency, never in a word like "đó".
        if !summary, matches(#"^ *(?:(?:VND|vnd) *[0-9Oo.,]+|[₫đĐ] *[0-9O.,]+|[0-9][0-9O.,]* *(?:VND|vnd|₫|đ)) *>? *$"#) {
            value = value.replacingOccurrences(of: "o", with: "0")
        }
        value = value.trimmingCharacters(in: .whitespaces)
        guard value.matches(#"^(0|[1-9][0-9]*|[1-9][0-9]{0,2}([.,])[0-9]{3}(?:\2[0-9]{3})*)$"#),
              let amount = Int64(value.filter(\.isNumber)), amount <= Portfolio.maximumAmount else { return nil }
        return amount
    }
}

private struct Reader {
    typealias Line = ScreenReading.Line
    let lines: [Line]
    let calendar: Calendar

    private func label(_ key: String) -> Line? {
        let found = lines.filter { $0.tail(after: key) != nil }
        return found.count == 1 ? found.first : nil
    }

    func read(capturedAt: Date?, now: Date) -> ScreenReading? {
        let headers = ["thong bao", "trung tam thong bao", "notifications", "notification center"]
        let titles = lines.filter { $0.box.midY < 0.3 && headers.contains($0.text.screenKey) }
        if let header = titles.min(by: { $0.box.midY < $1.box.midY }) {
            return .notices(notices(below: header, capturedAt: capturedAt, now: now))
        }
        if let total = label("tong tai san hom nay") {
            return balance(below: total)
        }
        let summary = label("so du kha dung")
        let card = label("so du hien tai")
        let success = label("giao dich thanh cong")
        guard [summary, card, success].compactMap({ $0 }).count == 1 else { return nil }
        if let success { return receipt(success) }
        if let card { return columns(card) }
        guard let summary, let limit = label("tong han muc"), summary.box.midY < limit.box.midY else { return nil }
        let bill = label("hoa don can thanh toan").flatMap { $0.box.midY > limit.box.midY ? $0 : nil }
        let due = label("ngay den han").flatMap { $0.box.midY > limit.box.midY ? $0 : nil }
        let next = [bill, due].compactMap { $0 }.min { $0.box.midY < $1.box.midY }
        guard let available = amount("so du kha dung", at: summary, until: limit),
              let total = amount("tong han muc", at: limit, until: next),
              total > 0, available <= total else { return nil }
        let owed = total - available
        let toPay = bill.flatMap { amount("hoa don can thanh toan", at: $0, until: due) }
        let dates = due.map { field("ngay den han", at: $0, until: bill) } ?? []
        let dueDate = dates.dropFirst().contains { date($0) != nil } ? nil : date(dates.first)
        return .debt(owed: owed, limit: total, toPay: toPay.flatMap { $0 <= owed ? $0 : nil }, due: dueDate)
    }

    private func balance(below total: Line) -> ScreenReading? {
        guard total.tail(after: "tong tai san hom nay") == "",
              !lines.contains(where: { $0.tail(after: "tong phai tra") != nil }) else { return nil }
        // Stop at the very next row. A hidden total must never fall through to the comparison or a fund.
        let nearby = lines.filter {
            $0.box.midY > total.box.maxY && $0.box.minY - total.box.maxY < 0.07
        }
        guard let row = baselines(nearby).first, row.box.maxX > total.box.minX, row.box.minX < total.box.maxX,
              let match = row.text.screenKey.wholeMatch(of: #/([0-9][0-9.,]* ?(?:d|₫|vnd)) ?[^\d]?/#),
              let amount = String(match.1).money else { return nil }
        return .balance(amount: amount)
    }

    private func columns(_ current: Line) -> ScreenReading? {
        guard let due = label("thanh toan den han"), current.box.midX < due.box.midX,
              abs(current.box.midY - due.box.midY) < 0.06 else { return nil }
        let split = (current.box.midX + due.box.midX) / 2
        let left = Reader(lines: lines.filter { $0.box.midX >= 0.05 && $0.box.midX < split }, calendar: calendar)
        let right = Reader(lines: lines.filter {
            $0.box.midX >= split && $0.box.midX <= 0.95 && $0.box.minX <= due.box.maxX + 0.06
        }, calendar: calendar)
        guard let available = left.label("han muc kha dung"), current.box.midY < available.box.midY,
              let owed = left.amount("so du hien tai", at: current, until: available),
              left.amount("han muc kha dung", at: available) != nil else { return nil }
        var values = right.field("thanh toan den han", at: due)
        let payment = takeMoney(&values)
        guard let payment, payment <= owed, let dueDate = date(values.first),
              !values.dropFirst().contains(where: { date($0) != nil }) else { return nil }
        return .debt(owed: owed, limit: nil, toPay: payment, due: dueDate)
    }

    // Join fragments on one baseline only after separating columns. Never concatenate digit runs.
    static func rows(_ input: [Line]) -> [[Line]] {
        var groups = [[Line]]()
        for line in input.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let prior = groups.last?.first, line.box.midY - prior.box.midY < min(line.box.height, prior.box.height) * 0.65 {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    private func baselines(_ input: [Line]) -> [Line] {
        Self.rows(input).map { group in
            let text = group.map(\.text).joined(separator: " ")
            return Line(text: text, box: group.reduce(CGRect.null) { $0.union($1.box) })
        }
    }

    private func notices(below header: Line, capturedAt: Date?, now: Date) -> [ScreenReading.Notice] {
        let rows = baselines(lines.filter {
            $0.box.midY > header.box.maxY && $0.box.maxX > 0.09 &&
                !$0.text.matches(#"^[•.·… ]{2,}$"#)
        })
        var result = [ScreenReading.Notice]()
        var time: Date?
        var previous: CGRect?
        var slack: TimeInterval = 0
        var parts = [Line]()
        func finish() {
            guard previous != nil, parts.count >= 2, let last = parts.last,
                  last.box.maxY < 0.999, !last.text.hasSuffix("…"), !last.text.hasSuffix("...") else { return }
            let text = parts.map { $0.text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            // Long sender and shop titles wrap too. Keep the title separate for the source parser.
            let body = text.firstIndex { $0.screenKey.matches(#"^(ban da|quy khach|so tien|giao dich thanh toan)\b"#) } ?? 1
            guard body > 0, !text[body].isEmpty,
                  last.box.maxY + 2 * last.box.height < 1 || last.text.hasSuffix(".") else { return }
            result.append(.init(title: text[..<body].joined(separator: " "),
                                body: text[body...].joined(separator: " "), date: time, slack: slack))
        }
        for row in rows {
            let key = row.text.screenKey.replacingOccurrences(of: #" *[•·.…]{2,}$"#, with: "",
                                                               options: .regularExpression)
            let separator = key.lastIndex { "•·▪".contains($0) }
            let stamp = key.range(of: #"(?:^| )([0-9]{1,2}:[0-9]{2}\b|[0-9]+ (?:giay|phut|gio) truoc$)"#,
                                  options: .regularExpression)
            let missingTime = ["chuyen tien", "nhan tien", "nap tien", "thanh toan"].contains(key)
            if separator != nil || stamp != nil || missingTime {
                finish()
                parts.removeAll()
                let start = separator.map { key.index(after: $0) } ?? stamp?.lowerBound ?? key.endIndex
                let stamp = String(key[start...]).screenKey
                let unknown = capturedAt == nil && !stamp.contains("/")
                let parsed = noticeDate(stamp, capturedAt: capturedAt ?? now, unknown: unknown)
                previous = parsed == nil ? nil : row.box
                time = unknown ? nil : parsed
                slack = stamp.hasSuffix("gio truoc") ? 3600 : 0
            } else if let prior = previous {
                if row.box.minY - prior.maxY > 2.5 * max(row.box.height, prior.height) {
                    finish()
                    previous = nil
                    parts.removeAll()
                } else {
                    parts.append(row)
                    previous = row.box
                }
            }
        }
        finish()
        return result
    }

    private func noticeDate(_ stamp: String, capturedAt: Date, unknown: Bool) -> Date? {
        if let relative = stamp.wholeMatch(of: #/([0-9]{1,3}) (giay|phut|gio) truoc/#),
           let count = Int(relative.1) {
            let seconds = relative.2 == "gio" ? 3600 : relative.2 == "phut" ? 60 : 1
            return capturedAt.addingTimeInterval(-Double(count * seconds))
        }
        guard let clock = stamp.wholeMatch(of: #/([0-9]{1,2}):([0-9]{2})(?: (.+))?/#),
              let hour = Int(clock.1), let minute = Int(clock.2), hour < 24, minute < 60 else { return nil }
        let day = String(clock.3 ?? "hom nay")
        let event: Date?
        if day == "hom qua" || day == "hom nay" {
            guard let base = calendar.date(byAdding: .day, value: day == "hom qua" ? -1 : 0, to: capturedAt)
            else { return nil }
            event = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base)
        } else {
            var full = day
            if let short = day.wholeMatch(of: #/[0-9]{1,2}[/]([0-9]{1,2})/#), let month = Int(short.1) {
                // Only infer a prior year across the year boundary. Tomorrow is not last year.
                let rollover = month - calendar.component(.month, from: capturedAt) > 6
                full += "/\(calendar.component(.year, from: capturedAt) - (rollover ? 1 : 0))"
            }
            event = date(full, hour: hour, minute: minute)
        }
        guard let event, unknown || event <= capturedAt else { return nil }
        return event
    }

    private func field(_ key: String, at anchor: Line, until next: Line? = nil, block: Bool = false) -> [String] {
        let box = anchor.box
        let tail = anchor.tail(after: key)
        // Stop before the save-recipient action, or an orphan bill under an inline limit.
        let inlineLimit = key == "tong han muc" && tail?.contains(where: \.isNumber) == true &&
            next?.tail(after: "hoa don can thanh toan") == nil
        let reach = inlineLimit ? 0.05 : (key == "toi" ? 0.09 : 0.16)
        let boundary = next.flatMap { $0.box.midY > box.midY ? $0.box.minY : nil }
        let bottom = min(box.maxY + reach, boundary ?? 1)
        let near = lines.filter {
            let dy = $0.box.midY - box.midY
            guard $0.box.midY < bottom else { return false }
            if $0.box == box { return $0.text != anchor.text }
            if abs(dy) < min(box.height, $0.box.height) * 0.65 {
                return $0.box.midX > box.midX && $0.box.minX - box.maxX <= 0.15
            }
            guard dy > 0 else { return false }
            if block && key != "giao dich thanh cong" { return $0.box.minX <= box.maxX + 0.22 }
            return $0.box.maxX > box.minX - 0.04 && $0.box.minX < box.maxX + 0.04
        }
        var parts = near
        if let tail, !tail.isEmpty { parts.append(Line(text: tail, box: box)) }
        let values = baselines(parts)
        let firstValue = block ? values.first(where: { $0.text.contains(where: \.isNumber) }) : values.first
        if !block || key == "giao dich thanh cong", let first = firstValue {
            guard first.box.maxX > box.minX, first.box.minX < box.maxX || first.box.midY <= box.maxY,
                  first.box.minY - box.maxY <= min(0.07, 3 * max(box.height, first.box.height)) else { return [] }
        }
        return values.map(\.text)
    }

    private func takeMoney(_ rows: inout [String], summary: Bool = false) -> Int64? {
        guard !rows.isEmpty else { return nil }
        var text = rows.removeFirst()
        let signs = ["d", "₫", "vnd"]
        if signs.contains(text.screenKey), !rows.isEmpty {
            text += " " + rows.removeFirst()
        } else if let next = rows.first, signs.contains(next.screenKey) {
            text += " " + rows.removeFirst()
        }
        return text.moneyValue(summary: summary)
    }

    private func amount(_ key: String, at anchor: Line, until next: Line? = nil) -> Int64? {
        var values = field(key, at: anchor, until: next)
        let summary = key == "so du kha dung" || key == "tong han muc" || key == "hoa don can thanh toan"
        let value = takeMoney(&values, summary: summary)
        for other in values {
            if other.screenKey == ">" { continue }
            if key == "hoa don can thanh toan", other.screenKey.contains("ngay den han") { break }
            if other.money != nil || other.screenKey.matches(#"^(?:(?:vnd|d|₫) *)?[0-9]"#) { return nil }
            break
        }
        return value
    }

    private func date(_ text: String?, hour: Int = 0, minute: Int = 0) -> Date? {
        guard let text, text.screenKey.matches(#"^[0-9]{1,2}(?:/| thang | )(?:[0-9]{1,2}|[a-z]{3})[ /][0-9]{4}$"#)
        else { return nil }
        let parts = text.screenKey.replacingOccurrences(of: " thang ", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "/" }).map(String.init)
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard parts.count == 3, let day = Int(parts[0]), let year = Int(parts[2]), (1900...9999).contains(year),
              let month = Int(parts[1]) ?? months.firstIndex(of: parts[1]).map({ $0 + 1 }),
              (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)),
              Credit.dayKey(date, calendar: calendar) == year * 10_000 + month * 100 + day else { return nil }
        return date
    }

    private func receipt(_ success: Line) -> ScreenReading? {
        guard let from = label("tu"), let to = label("toi"),
              success.box.midY < from.box.midY, from.box.midY < to.box.midY else { return nil }
        let sender = field("tu", at: from, until: to, block: true)
        guard !sender.isEmpty, !sender.contains(where: {
            $0.screenKey.contains("bank") || $0.screenKey.contains("ngan hang") ||
                $0.matches(#"[-–—]\s*[0-9]"#) || $0.filter(\.isNumber).count >= 6
        }) else { return nil }
        // Buttons and explanatory captions share the header. Keep every numeric row so a second amount fails.
        var header = field("giao dich thanh cong", at: success, until: from, block: true).filter {
            $0.contains(where: \.isNumber) || ["d", "₫", "vnd"].contains($0.screenKey)
        }
        guard let amount = takeMoney(&header), amount > 0, !lines.contains(where: {
            success.box.midY < $0.box.midY && $0.box.midY < from.box.midY && $0.text.money.map { $0 != amount } == true
        }) else { return nil }
        let details = header.joined(separator: " ").screenKey
        guard details.matches(#"^[0-9]{1,2}:[0-9]{2} *- *[0-9]{1,2}/[0-9]{1,2}/[0-9]{4} *- *ma giao dich: *# *[0-9]+ *>?$"#)
        else { return nil }
        let digits = details.split(whereSeparator: { !$0.isNumber })
        guard digits.count == 6, let hour = Int(digits[0]), let minute = Int(digits[1]),
              let time = date(digits[2...4].joined(separator: "/"), hour: hour, minute: minute) else { return nil }
        let target = field("toi", at: to, block: true)
        guard let receiver = target.first, receiver.contains(where: \.isLetter),
              !receiver.screenKey.matches(#"^(luu( nguoi nhan.*)?|chia se|chuyen them|chia tien)$"#),
              receiver.filter(\.isNumber).count < 6, receiver.money == nil else { return nil }
        let bank = target.dropFirst().first.flatMap { text -> String? in
            guard let suffix = text.range(of: #"\s*[-–]\s*[0-9][0-9 ]*$"#, options: .regularExpression) else { return nil }
            return String(text[..<suffix.lowerBound])
        }
        return .payment(amount: amount, date: time, reference: String(digits[5]), receiver: receiver, bank: bank)
    }
}

extension Posting {
    /// Match only against saved rows. A push can explain one item, never its equal neighbour.
    public func moMoMatches(in page: [Row], slack: [ID: TimeInterval] = [:]) -> (existing: Set<ID>, possible: Set<ID>) {
        let saved = rows.values.filter { $0.notice?.source == .momo }
        // The sender or shared fund payer is named only in the title.
        func body(_ row: Row) -> String {
            let body = row.notice?.body ?? ""
            let named = row.direction == .incoming || body.screenKey.hasPrefix("giao dich thanh toan ")
            return ((named ? row.notice?.title ?? "" : "") + body).screenKey.filter { $0.isLetter || $0.isNumber }
        }
        func rank(_ item: Row, _ prior: Row) -> (TimeInterval, ID) {
            (abs(item.date.timeIntervalSince(prior.date)), prior.id)
        }
        var possible = Set<ID>()
        let choices = page.map { item -> [Row] in
            let text = body(item)
            return saved.filter { prior in
                let gap = abs(item.date.timeIntervalSince(prior.date))
                guard item.direction == prior.direction, item.amount == prior.amount, gap <= 70 * 60 else { return false }
                let tolerance = slack[item.id] ?? 0
                if tolerance < 3600, item.syncID?.hasPrefix(ScreenReading.Notice.hourPrefix) != true,
                   prior.syncID?.hasPrefix(ScreenReading.Notice.hourPrefix) != true,
                   gap <= DuplicateRule.window + tolerance, !text.isEmpty, body(prior) == text { return true }
                possible.insert(item.id)
                return false
            }.sorted { rank(item, $0) < rank(item, $1) }
        }
        let order = page.indices.filter { !choices[$0].isEmpty }.sorted { a, b in
            rank(page[a], choices[a][0]) < rank(page[b], choices[b][0])
        }
        var owner = [ID: Int]()
        // Reassign an earlier match if it has another eligible push in the window.
        func pair(_ index: Int, visited: inout Set<ID>) -> Bool {
            for prior in choices[index] where visited.insert(prior.id).inserted {
                if let other = owner[prior.id], !pair(other, visited: &visited) { continue }
                owner[prior.id] = index
                return true
            }
            return false
        }
        for index in order {
            var visited = Set<ID>()
            _ = pair(index, visited: &visited)
        }
        let existing = Set(owner.values.map { page[$0].id })
        return (existing, possible.subtracting(existing))
    }

    /// A held page row must never release a different payment or move a posting across a wallet anchor.
    public func preservesLedger(_ before: Self) -> Bool {
        let held = rows.values.filter {
            before.rows[$0.id] == nil && $0.notice?.source == .momo && $0.possibleDuplicate && !$0.matchesEntry
        }
        for (id, old) in before.rows {
            guard let row = rows[id] else { return false }
            if old == row { continue }
            guard old.amount == row.amount, old.direction == row.direction, old.isHistoryOnly == row.isHistoryOnly,
                  old.card == row.card, old.otherCard == row.otherCard, old.delta == row.delta,
                  old.enteredAt == row.enteredAt, old.otherEnteredAt == row.otherEnteredAt,
                  old.transfer == row.transfer, old.joinID == row.joinID, old.date == row.date,
                  old.countedByUser == row.countedByUser else { return false }
            if old.possibleDuplicate == row.possibleDuplicate, old.matchesEntry == row.matchesEntry,
               old.item.isCounted == row.item.isCounted, old.coveredAt == row.coveredAt { continue }
            let bank = row.notice?.source == .techcombank
            let newlyMatched = bank && row.balance != nil && !old.matchesEntry && row.matchesEntry &&
                row.possibleDuplicate && old.coveredAt == row.coveredAt
            let newlyCovered = row.notice == nil && old.coveredAt == nil && row.coveredAt != nil &&
                old.possibleDuplicate == row.possibleDuplicate && old.matchesEntry == row.matchesEntry &&
                rows.values.contains { bankRow in
                    bankRow.notice?.source == .techcombank && bankRow.matchesEntry && bankRow.balance != nil &&
                        bankRow.date == row.coveredAt && bankRow.amount == row.amount && bankRow.direction == row.direction
                }
            guard newlyMatched || newlyCovered, let date = (bank ? row.date : row.coveredAt),
                  held.contains(where: {
                      $0.amount == row.amount && $0.direction == row.direction &&
                          abs($0.date.timeIntervalSince(date)) <= DuplicateRule.window
                  }) else { return false }
        }
        // A MoMo page never moves the bank wallet, whatever it covers.
        return cards.values.allSatisfy { $0.role != .automatic || wallet($0.id)?.amount == before.wallet($0.id)?.amount }
    }
}
