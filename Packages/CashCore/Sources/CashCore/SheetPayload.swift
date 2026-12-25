import Foundation

public struct SheetConnection {
    public let url: URL
    public let token: String

    public init?(code: String) {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "#", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, !parts[1].contains(where: \.isWhitespace),
              let url = URL(string: String(parts[0])), url.scheme == "https", url.host == "script.google.com",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil,
              url.path(percentEncoded: true).range(
                of: #"^/(?:macros|a/macros/[A-Za-z0-9.-]+)/s/[A-Za-z0-9_-]+/exec$"#,
                options: .regularExpression
              ) != nil else { return nil }
        self.url = url
        token = String(parts[1])
    }
}

public struct SheetPayload: Encodable {
    private let token: String
    private let notices: [SheetNotice]
    private let assets: [SheetAsset]
    public let deletedIDs: [String]
    private let timeZone: String
    private let gold: SheetGold?
    private let credits: [SheetCredit]?

    public init(token: String, notices: [SheetNotice], assets: [SheetAsset], deletedIDs: [String],
                timeZone: String = TimeZone.current.identifier, gold: SheetGold? = nil,
                credits: [SheetCredit]? = nil) {
        self.token = token
        self.notices = notices
        self.assets = assets
        self.deletedIDs = deletedIDs
        self.timeZone = timeZone
        self.gold = gold
        self.credits = credits
    }
}

// Only these value types cross the wire. Dates are Unix milliseconds for JavaScript Date.
private func milliseconds(_ date: Date) -> Int64 {
    let value = (date.timeIntervalSince1970 * 1000).rounded(.down)
    return Int64(exactly: value) ?? (value < 0 ? .min : .max)
}

public struct SheetNotice: Encodable {
    private let id: String
    private let time: Int64
    private let bank: String
    private let direction: String?
    private let amount: Int64?
    private let memo: String?
    private let status: String
    private let category: String

    public init<ID>(id: String, bank: String, item: LedgerItem<ID>, memo: String?, category: String? = nil) {
        let review = item.needsReview || item.direction == nil || item.amount == nil
        self.id = id
        time = milliseconds(item.date)
        self.bank = bank
        let transfer = review || item.possibleDuplicate ? nil : item.transfer?.rawValue
        self.category = transfer ?? (item.isRefund ? "Hoàn tiền" : category ?? "Chưa phân loại")
        direction = item.direction?.rawValue
        amount = review ? nil : item.amount
        self.memo = review ? nil : memo.map(Self.redactedMemo)
        if item.isCounted {
            status = "Đã tính"
        } else if review {
            status = "Cần xem lại"
        } else {
            status = transfer ?? "Có thể trùng"
        }
    }

    static func redactedMemo(_ text: String) -> String {
        // Older parsers can leave differently capitalized balance labels in the memo.
        let label = #"(?i)\s*\b(?:số\s+dư|tài\s+khoản|tk)\b\s*[:：]?\s*"#
        // Keep text after a numeric value. For malformed fields, omit the rest of that line.
        let value = #"(?:[+\-−]?\s*(?:VN[DĐ]\s*)?\d(?:[\d.,\s-]*\d)?\b(?:\s*VN[DĐ]\b)?|.*)"#
        let lines = text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isNewline).map {
            String($0).replacingOccurrences(of: label + value, with: "", options: .regularExpression)
        }.filter { !$0.isEmpty }
        return Self.redact(lines.joined(separator: "\n"))
    }

    private static let longNumber = try! NSRegularExpression(pattern: #"\d(?:[\s.\p{Pd}−]*\d){8,}"#)

    public static func redact(_ memo: String) -> String {
        let matches = longNumber.matches(in: memo, range: NSRange(memo.startIndex..., in: memo))
        let result = NSMutableString(string: memo)
        for match in matches.reversed() {
            let digits = result.substring(with: match.range).filter(\.isNumber)
            result.replaceCharacters(in: match.range, with: "••••" + String(digits.suffix(4)))
        }
        return result as String
    }
}

public struct SheetCredit: Encodable {
    private let name: String
    private let kind: String
    private let owed: Int64
    private let limit: Int64?
    private let toPay: Int64?
    private let due: Int64?
    private let updated: Int64

    public init(name: String, kind: CreditKind, owed: Int64, limit: Int64? = nil,
                toPay: Int64? = nil, due: Date? = nil, updated: Date) {
        self.name = name
        self.kind = kind.rawValue
        self.owed = owed
        self.limit = limit
        self.toPay = toPay
        self.due = due.map(milliseconds)
        self.updated = milliseconds(updated)
    }
}

public struct SheetAsset: Encodable {
    private let name: String
    private let amount: Int64
    private let percent: Int
    private let updated: Int64

    public init(name: String, amount: Int64, percent: Int, updated: Date) {
        self.name = name
        self.amount = amount
        self.percent = percent
        self.updated = milliseconds(updated)
    }
}
