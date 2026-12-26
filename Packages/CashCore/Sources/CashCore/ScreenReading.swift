import Foundation

public enum ScreenReading: Equatable, Sendable {
    case debt(owed: Int64, limit: Int64?, toPay: Int64?, due: Date?)
    case payment(amount: Int64, date: Date, reference: String, receiver: String, bank: String?)

    public struct Line: Sendable {
        public let text: String
        /// Unit coordinates with the origin at the top left.
        public let box: CGRect

        public init(text: String, box: CGRect) {
            self.text = text
            self.box = box
        }

        fileprivate var key: String { text.screenKey }
    }

    public static func read(_ lines: [Line], calendar: Calendar = Prices.calendar) -> Self? {
        Reader(lines: lines.filter { !$0.text.isEmpty && !$0.box.isEmpty }, calendar: calendar).read()
    }
}

private extension String {
    var screenKey: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
            .replacingOccurrences(of: "đ", with: "d")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func matches(_ pattern: String) -> Bool {
        range(of: pattern, options: .regularExpression) != nil
    }

    var money: Int64? {
        var value = screenKey
        if value.hasSuffix(">") { value.removeLast() }
        value = value.trimmingCharacters(in: .whitespaces)
        for token in ["vnd", "d", "₫"] {
            if value.hasPrefix(token) { value.removeFirst(token.count); break }
            if value.hasSuffix(token) { value.removeLast(token.count); break }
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
        let found = lines.filter { $0.key == key || $0.key.hasPrefix(key + ":") || $0.key.hasPrefix(key + " ") }
        return found.count == 1 ? found.first : nil
    }

    func read() -> ScreenReading? {
        let summary = label("so du kha dung")
        let card = label("so du hien tai")
        let success = label("giao dich thanh cong")
        guard [summary, card, success].compactMap({ $0 }).count == 1 else { return nil }
        if let success { return receipt(success) }
        if let card { return columns(card) }
        guard let summary, let limit = label("tong han muc"), let bill = label("hoa don can thanh toan"),
              let due = label("ngay den han"),
              summary.box.midY < limit.box.midY, limit.box.midY < bill.box.midY, bill.box.midY < due.box.midY,
              let available = amount("so du kha dung", at: summary, until: limit),
              let total = amount("tong han muc", at: limit, until: bill),
              let toPay = amount("hoa don can thanh toan", at: bill, until: due),
              total > 0, available <= total, toPay <= total - available else { return nil }
        let dates = field("ngay den han", at: due)
        guard let dueDate = date(dates.first), !dates.dropFirst().contains(where: { date($0) != nil }) else { return nil }
        return .debt(owed: total - available, limit: total, toPay: toPay, due: dueDate)
    }

    private func columns(_ current: Line) -> ScreenReading? {
        guard let due = label("thanh toan den han"), current.box.midX < due.box.midX,
              abs(current.box.midY - due.box.midY) < 0.06 else { return nil }
        let split = (current.box.midX + due.box.midX) / 2
        let left = Reader(lines: lines.filter { $0.box.midX >= 0.05 && $0.box.midX < split }, calendar: calendar)
        let right = Reader(lines: lines.filter { $0.box.midX >= split && $0.box.midX <= 0.95 }, calendar: calendar)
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
    private func rows(_ input: [Line]) -> [String] {
        var groups = [[Line]]()
        for line in input.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let prior = groups.last?.first, line.box.midY - prior.box.midY < min(line.box.height, prior.box.height) * 0.65 {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { group in
            group.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        }
    }

    private func field(_ key: String, at anchor: Line, until next: Line? = nil) -> [String] {
        let box = anchor.box
        let bottom = min(box.maxY + 0.16, next.map { $0.box.minY } ?? 1)
        let near = lines.filter {
            let dy = $0.box.midY - box.midY
            guard $0.box.midY < bottom else { return false }
            if $0.box == box { return $0.text != anchor.text }
            if abs(dy) < min(box.height, $0.box.height) * 0.65 { return $0.box.midX > box.midX }
            return dy > 0 && $0.box.maxX >= box.minX - 0.06 && $0.box.minX <= box.maxX + 0.06
        }
        var parts = near
        let original = anchor.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let tail = original.dropFirst(key.count).drop { $0 == ":" || $0 == " " }
        if !tail.isEmpty { parts.append(Line(text: String(tail), box: box)) }
        return rows(parts)
    }

    private func takeMoney(_ rows: inout [String]) -> Int64? {
        guard !rows.isEmpty else { return nil }
        var text = rows.removeFirst()
        let signs = ["d", "₫", "vnd"]
        if signs.contains(text.screenKey), !rows.isEmpty {
            text += " " + rows.removeFirst()
        } else if let next = rows.first, signs.contains(next.screenKey) {
            text += " " + rows.removeFirst()
        }
        return text.money
    }

    private func amount(_ key: String, at anchor: Line, until next: Line? = nil) -> Int64? {
        var values = field(key, at: anchor, until: next)
        let value = takeMoney(&values)
        for other in values {
            if other.screenKey == ">" { continue }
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
        var header = field("giao dich thanh cong", at: success, until: from)
        guard let amount = takeMoney(&header), amount > 0 else { return nil }
        let details = header.joined(separator: " ").screenKey
        guard details.matches(#"^[0-9]{1,2}:[0-9]{2} *- *[0-9]{1,2}/[0-9]{1,2}/[0-9]{4} *- *ma giao dich: *# *[0-9]+ *>?$"#)
        else { return nil }
        let digits = details.split(whereSeparator: { !$0.isNumber })
        guard digits.count == 6, let hour = Int(digits[0]), let minute = Int(digits[1]),
              let time = date(digits[2...4].joined(separator: "/"), hour: hour, minute: minute) else { return nil }
        let target = field("toi", at: to)
        guard let receiver = target.first, receiver.contains(where: \.isLetter),
              receiver.filter(\.isNumber).count < 6, receiver.money == nil else { return nil }
        let bank = target.dropFirst().first.flatMap { text -> String? in
            guard let suffix = text.range(of: #"\s*[-–]\s*[0-9][0-9 ]*$"#, options: .regularExpression) else { return nil }
            return String(text[..<suffix.lowerBound])
        }
        return .payment(amount: amount, date: time, reference: String(digits[5]), receiver: receiver, bank: bank)
    }
}
