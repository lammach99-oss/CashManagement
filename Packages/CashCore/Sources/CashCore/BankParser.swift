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
                                 carriesBalance: false, mayRepeat: .techcombank, templateVersion: 2,
                                 parser: BankParser.momo)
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
    enum WalletEvent: Equatable {
        case bankTopUp, momoTopUp, sentToBank(String?)
    }
    let walletEvent: WalletEvent?

    public var momoSenderPhone: String? {
        guard direction == .incoming,
              let sender = description.wholeMatch(of: #/[0-9]+-(0[0-9]{9})-[^-\r\n]+ chuyen tien qua MoMo/#)
        else { return nil }
        return String(sender.1)
    }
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
        let text = memo.joined(separator: "\n")
        let deposit = text.wholeMatch(of:
            #/NAP\s+VI\s+MOMO\s+[0-9]+\s+([0-9]+)\s+VND\s+[0-9]{1,4}[/.-][0-9]{1,2}[/.-][0-9]{1,4}\s+[0-9]{1,2}:[0-9]{2}(?::[0-9]{2})?/#)
        let topUp = direction == .outgoing && deposit?.1 == Substring(String(amount))
        return .parsed(Transaction(direction: direction, amount: amount, balance: balance,
                                   accountLast4: account, description: text, walletEvent: topUp ? .bankTopUp : nil))
    }

    fileprivate static func momo(_ notice: BankNotice) -> ParseResult {
        func normalized(_ text: String) -> String {
            text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard normalized(notice.subtitle).isEmpty else { return .needsReview(.noTemplate) }
        let title = normalized(notice.title)
        let body = normalized(notice.body)
        let status = #/thất bại|không thành công|đang xử lý|bị từ chối|hoàn tiền/#
        guard title.lowercased().firstMatch(of: status) == nil else { return .needsReview(.noTemplate) }

        if let sender = title.wholeMatch(of: #/Nhận tiền chuyển khoản từ (VND-TGTT-[\p{L} '-]+)/#),
           let receipt = body.wholeMatch(of: #/Số tiền ([0-9.]+) ?(?:đ|₫|VND) ?, ?kèm lời nhắn ?: ?"([^"]*)" ?\./#) {
            let message = String(receipt.2).replacingOccurrences(of: #"(?i)\bFT[0-9]+\b"#, with: "",
                                                                 options: .regularExpression)
            let text = normalized(message)
            return payment(.incoming, receipt.1, text.isEmpty ? String(sender.1) : "\(sender.1): \(text)")
        }
        guard body.lowercased().firstMatch(of: status) == nil else { return .needsReview(.noTemplate) }

        func payment(_ direction: Direction, _ digits: Substring, _ memo: String,
                     _ event: Transaction.WalletEvent? = nil) -> ParseResult {
            guard let amount = grouped(digits, separator: "."), amount > 0 else { return .needsReview(.noTemplate) }
            let safeMemo = memo.replacing(#/[0-9](?:[\s./\p{Pd}−()+]*[0-9]){8,}/#) { match in
                "••••" + String(match.output.filter(\.isNumber).suffix(4))
            }
            return .parsed(Transaction(direction: direction, amount: amount, balance: nil,
                                       accountLast4: nil, description: safeMemo, walletEvent: event))
        }

        if let payer = title.wholeMatch(of: #/([\p{L} '’-]+) đã thanh toán dịch vụ bằng tiền Quỹ/#),
           let receipt = body.wholeMatch(of:
               #/Giao dịch thanh toán ([0-9.]+) ?(?:đ|₫|VND) bằng quỹ ([\p{L}\p{P}0-9 +]+) thành công ?\./#) {
            let fund = receipt.2
            guard payer.1.contains(where: \.isLetter), fund.contains(where: { $0.isLetter || $0.isNumber }),
                  fund.lowercased().firstMatch(of: #/[0-9] ?(?:đ(?:ồng)?\b|vnd\b)|\bvnd ?[0-9]|[0-9][.,][0-9]{3}/#) == nil,
                  (title + " " + body).lowercased().firstMatch(of: #/đang chờ|chờ xử lý|chờ xác nhận|từ chối|chưa thành công/#) == nil
            else { return .needsReview(.noTemplate) }
            return payment(.outgoing, receipt.1, "\(payer.1), quỹ \(fund)")
        }
        if title == "Chuyển tiền thành công",
           let transfer = body.wholeMatch(of:
               #/Bạn đã chuyển thành công số tiền ([0-9.]+) ?(?:đ|₫|VND) đến ([\p{L}0-9 &.,/'-]+) ?\(([\p{L}0-9 &.,/'-]+)\) ?, ?số tài khoản (\*{3} ?[0-9]{4}|[0-9]{4,}) ?\./#) {
            let receiver = transfer.2.trimmingCharacters(in: .whitespaces)
            let bank = transfer.3.trimmingCharacters(in: .whitespaces)
            guard !receiver.isEmpty, !bank.isEmpty,
                  ![receiver, bank].contains(where: { $0.firstMatch(of: #/[0-9] ?(?:đ|VND)\b/#) != nil })
            else { return .needsReview(.noTemplate) }
            let destination = String(transfer.4.suffix(4))
            return payment(.outgoing, transfer.1, receiver, bank == "Techcombank" ? .sentToBank(destination) : nil)
        }
        if title == "Nạp tiền thành công",
           let deposit = body.wholeMatch(of:
               #/Quý Khách đã nạp thành công số tiền ([0-9.]+) ?(?:đ|₫|VND) từ Ngân hàng Techcombank vào Ví MoMo ?\./#) {
            return payment(.incoming, deposit.1, "Nạp tiền từ Techcombank", .momoTopUp)
        }
        if let shop = title.wholeMatch(of: #/Thanh toán (.+) thành công/#),
           let receipt = body.wholeMatch(of:
               #/Bạn đã thực hiện thanh toán thành công cho (.+) với số tiền ([0-9.]+) ?(?:đ|₫|VND) ?\. ?Nhấn để kiểm tra giao dịch ngay bạn nhé ?\./#),
           shop.1 == receipt.1 {
            return payment(.outgoing, receipt.2, String(shop.1))
        }
        return .needsReview(.noTemplate)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte)
    }

    private static func vnd(_ text: Substring) -> Int64? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("VND") else { return nil }
        let number = value.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
        return grouped(number[...], separator: ",")
    }

    private static func grouped(_ number: Substring, separator: Character) -> Int64? {
        guard number == "0" || number.first != "0" else { return nil }
        let groups = number.split(separator: separator, omittingEmptySubsequences: false)
        guard let first = groups.first, !first.isEmpty,
              (separator == "," && groups.count == 1) || first.utf8.count <= 3,
              groups.dropFirst().allSatisfy({ $0.utf8.count == 3 }),
              groups.allSatisfy({ $0.utf8.allSatisfy(isDigit) }) else { return nil }
        return Int64(groups.joined(separator: ""))
    }
}
