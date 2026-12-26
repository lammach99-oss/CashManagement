#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public enum ScreenReading: Equatable, Sendable {
    case debt(owed: Int64, limit: Int64?, toPay: Int64?, due: Date?)
    case payment(amount: Int64, date: Date, reference: String, receiver: String, bank: String?)
    case notices([Notice])

    public struct Notice: Equatable, Sendable {
        public let title: String
        public let body: String
        public let date: Date
        /// "2 giờ trước" can be almost an hour older than the date computed from it.
        public let slack: TimeInterval

        public init(title: String, body: String, date: Date, slack: TimeInterval = 0) {
            self.title = title
            self.body = body
            self.date = date
            self.slack = slack
        }

        public var input: BankNotice {
            BankNotice(source: .momo, title: title, subtitle: "", body: body, receivedAt: date)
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

        fileprivate func tail(after label: String) -> String? {
            let words = text.split(whereSeparator: \.isWhitespace)
            func match(_ value: String) -> String? {
                let key = value.screenKey
                guard key == label || key.hasPrefix(label + ":") || key.hasPrefix(label + " ") else { return nil }
                return String(value.dropFirst(label.count).drop { $0 == ":" || $0 == " " })
            }
            if let tail = match(words.joined(separator: " ")) { return tail }
            // An info icon can be a single letter, a circled glyph or punctuation.
            guard let icon = words.first, icon.count <= 3, !icon.contains(where: \.isNumber),
                  icon.filter(\.isLetter).count <= 1 else { return nil }
            return match(words.dropFirst().joined(separator: " "))
        }
    }

    public static func read(_ lines: [Line], capturedAt: Date = Date(), calendar: Calendar = Prices.calendar) -> Self? {
        let reader = Reader(lines: lines.filter { !$0.text.isEmpty && !$0.box.isEmpty }, calendar: calendar)
        return reader.read(capturedAt: capturedAt)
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
        let found = lines.filter { $0.tail(after: key) != nil }
        return found.count == 1 ? found.first : nil
    }

    func read(capturedAt: Date) -> ScreenReading? {
        let headers = ["thong bao", "trung tam thong bao", "notifications", "notification center"]
        let titles = lines.filter { $0.box.midY < 0.3 && headers.contains($0.text.screenKey) }
        if let header = titles.min(by: { $0.box.midY < $1.box.midY }) {
            return .notices(notices(below: header, capturedAt: capturedAt))
        }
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
    private func baselines(_ input: [Line]) -> [Line] {
        var groups = [[Line]]()
        for line in input.sorted(by: { $0.box.midY < $1.box.midY }) {
            if let prior = groups.last?.first, line.box.midY - prior.box.midY < min(line.box.height, prior.box.height) * 0.65 {
                groups[groups.count - 1].append(line)
            } else {
                groups.append([line])
            }
        }
        return groups.map { group in
            let text = group.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
            return Line(text: text, box: group.reduce(CGRect.null) { $0.union($1.box) })
        }
    }

    private func rows(_ input: [Line]) -> [String] { baselines(input).map(\.text) }

    private func notices(below header: Line, capturedAt: Date) -> [ScreenReading.Notice] {
        let rows = baselines(lines.filter {
            $0.box.midY > header.box.maxY && $0.box.maxX > 0.09 &&
                !$0.text.matches(#"^[•.·… ]{2,}$"#)
        })
        var result = [ScreenReading.Notice]()
        var time: Date?
        var slack: TimeInterval = 0
        var parts = [Line]()
        func finish() {
            guard let time, parts.count >= 2, let last = parts.last,
                  last.box.maxY < 0.999, !last.text.hasSuffix("…"), !last.text.hasSuffix("...") else { return }
            let text = parts.map { $0.text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            // Long sender and shop titles wrap too. Keep the title separate for the source parser.
            let body = text.firstIndex { $0.screenKey.matches(#"^(ban da|quy khach|so tien)\b"#) } ?? 1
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
                time = noticeDate(stamp, capturedAt: capturedAt)
                slack = stamp.hasSuffix("gio truoc") ? 3600 : 0
            } else if time != nil {
                parts.append(row)
            }
        }
        finish()
        return result
    }

    private func noticeDate(_ stamp: String, capturedAt: Date) -> Date? {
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
        guard let event, event <= capturedAt else { return nil }
        return event
    }

    private func field(_ key: String, at anchor: Line, until next: Line? = nil, block: Bool = false) -> [String] {
        let box = anchor.box
        // The save-recipient action follows the name and bank. Never use it as the receiver.
        let bottom = min(box.maxY + (key == "toi" ? 0.09 : 0.16), next.map { $0.box.minY } ?? 1)
        let near = lines.filter {
            let dy = $0.box.midY - box.midY
            guard $0.box.midY < bottom else { return false }
            if $0.box == box { return $0.text != anchor.text }
            if abs(dy) < min(box.height, $0.box.height) * 0.65 { return $0.box.midX > box.midX }
            return dy > 0 && (block || ($0.box.maxX >= box.minX - 0.06 && $0.box.minX <= box.maxX + 0.06))
        }
        var parts = near
        if let tail = anchor.tail(after: key), !tail.isEmpty { parts.append(Line(text: tail, box: box)) }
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
        let sender = field("tu", at: from, until: to, block: true)
        guard !sender.isEmpty, !sender.contains(where: {
            $0.screenKey.contains("bank") || $0.screenKey.contains("ngan hang") ||
                $0.matches(#"[-–—]\s*[0-9]"#) || $0.filter(\.isNumber).count >= 6
        }) else { return nil }
        // Buttons and explanatory captions share the header. Keep every numeric row so a second amount fails.
        var header = field("giao dich thanh cong", at: success, until: from, block: true).filter {
            $0.contains(where: \.isNumber) || ["d", "₫", "vnd"].contains($0.screenKey)
        }
        guard let amount = takeMoney(&header), amount > 0 else { return nil }
        let details = header.joined(separator: " ").screenKey
        guard details.matches(#"^[0-9]{1,2}:[0-9]{2} *- *[0-9]{1,2}/[0-9]{1,2}/[0-9]{4} *- *ma giao dich: *# *[0-9]+ *>?$"#)
        else { return nil }
        let digits = details.split(whereSeparator: { !$0.isNumber })
        guard digits.count == 6, let hour = Int(digits[0]), let minute = Int(digits[1]),
              let time = date(digits[2...4].joined(separator: "/"), hour: hour, minute: minute) else { return nil }
        let target = field("toi", at: to, block: true)
        guard let receiver = target.first, receiver.contains(where: \.isLetter),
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
    public func existingMoMo(in page: [Row], slack: [ID: TimeInterval] = [:]) -> Set<ID> {
        let saved = rows.values.filter { $0.notice?.source == .momo }
        func rank(_ item: Row, _ prior: Row) -> (Int, TimeInterval, ID) {
            (item.notice?.body == prior.notice?.body ? 0 : 1, abs(item.date.timeIntervalSince(prior.date)), prior.id)
        }
        let choices = page.map { item in
            saved.filter {
                $0.direction == item.direction && $0.amount == item.amount &&
                    $0.date.timeIntervalSince(item.date) <= DuplicateRule.window &&
                    item.date.timeIntervalSince($0.date) <= DuplicateRule.window + (slack[item.id] ?? 0)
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
        return Set(owner.values.map { page[$0].id })
    }
}
