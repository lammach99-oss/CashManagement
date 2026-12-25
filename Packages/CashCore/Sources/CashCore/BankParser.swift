import Foundation

public enum WalletRole: String {
    case automatic, cash
}

public struct SourceProfile {
    public let name: String
    public let walletName: String
    public let wallet: WalletRole
    public let carriesBalance: Bool
    public let mayRepeat: BankSource?
    public let templateVersion: Int
    fileprivate let parser: ((BankNotice) -> ParseResult)?

    public var feedsAutomatic: Bool { wallet == .automatic }
    public var noTemplateMessage: String { "Chưa có mẫu thông báo \(name)." }

    public func shouldRetry(version: Int?, missingTemplate: Bool) -> Bool {
        missingTemplate && parser != nil && (version ?? 0) < templateVersion
    }
}

public enum BankSource: String {
    case techcombank, momo

    public var profile: SourceProfile {
        switch self {
        case .techcombank:
            return SourceProfile(name: "Techcombank", walletName: "Techcombank", wallet: .automatic,
                                 carriesBalance: true, mayRepeat: nil, templateVersion: 1,
                                 parser: BankParser.techcombank)
        case .momo:
            return SourceProfile(name: "MoMo", walletName: "Tiền mặt, MoMo", wallet: .cash,
                                 carriesBalance: false, mayRepeat: .techcombank, templateVersion: 0, parser: nil)
        }
    }
}

public struct BankNotice: Equatable {
    public let source: BankSource
    public let title: String
    public let subtitle: String
    public let body: String
    public let receivedAt: Date

    public init(source: BankSource, title: String, subtitle: String, body: String, receivedAt: Date) {
        self.source = source
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.receivedAt = receivedAt
    }
}

public enum Direction: String {
    case incoming, outgoing
}

public struct Transaction {
    public let direction: Direction
    public let amount: Int64
    public let balance: Int64?
    public let accountLast4: String?
    public let description: String
}

public enum ReviewReason: String {
    case invalidTitle = "invalid signed VND title"
    case noTemplate = "no template yet"
}

public enum ParseResult {
    case parsed(Transaction)
    case needsReview(ReviewReason)
}

public enum BankParser {
    public static func parse(_ notice: BankNotice) -> ParseResult {
        notice.source.profile.parser?(notice) ?? .needsReview(.noTemplate)
    }

    fileprivate static func techcombank(_ notice: BankNotice) -> ParseResult {
        let title = notice.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let direction: Direction
        switch title.first {
        case "+": direction = .incoming
        // Outgoing title is an assumption until a real Techcombank sample is available.
        case "-", "−": direction = .outgoing
        default: return .needsReview(.invalidTitle)
        }
        guard let amount = vnd(title.dropFirst()), amount > 0 else {
            return .needsReview(.invalidTitle)
        }

        var balance: Int64?
        var sawBalance = false
        var account: String?
        var memo: [String] = []
        for rawLine in notice.body.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Drop the whole account line even when the value is malformed.
            if let prefix = line.range(of: #"(?i)^(?:tài\s+khoản|tk)\b\s*[:：]?\s*"#, options: .regularExpression) {
                let digits = line[prefix.upperBound...]
                // A memo may also start with "TK"; it must not erase the account already read.
                if account == nil, digits.utf8.count >= 4, digits.utf8.allSatisfy(isDigit) {
                    account = String(digits.suffix(4))
                }
                continue
            }
            if let colon = line.firstIndex(of: ":") {
                let label = line[..<colon].split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let value = line[line.index(after: colon)...]
                if label == "Số dư" {
                    balance = sawBalance ? nil : vnd(value)
                    sawBalance = true
                    continue
                }
            }
            memo.append(line)
        }
        return .parsed(Transaction(direction: direction, amount: amount, balance: balance,
                                   accountLast4: account, description: memo.joined(separator: "\n")))
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte)
    }

    private static func vnd(_ text: Substring) -> Int64? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("VND") else { return nil }
        let number = value.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
        guard number == "0" || number.first != "0" else { return nil }
        let groups = number.split(separator: ",", omittingEmptySubsequences: false)
        guard let first = groups.first, !first.isEmpty,
              groups.count == 1 || first.utf8.count <= 3,
              groups.dropFirst().allSatisfy({ $0.utf8.count == 3 }),
              groups.allSatisfy({ $0.utf8.allSatisfy(isDigit) }) else { return nil }
        return Int64(groups.joined(separator: ""))
    }
}
