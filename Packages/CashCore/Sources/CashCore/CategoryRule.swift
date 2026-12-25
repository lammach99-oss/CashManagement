import Foundation

public struct CategoryRule: Equatable {
    public struct Row {
        let memo: String
        let direction: Direction
        let categoryID: String?

        public init(memo: String, direction: Direction, categoryID: String?) {
            self.memo = memo
            self.direction = direction
            self.categoryID = categoryID
        }
    }

    private static let referenceLabels: Set<String> = [
        "REF", "REFERENCE", "GD", "MA", "SO", "FT", "ID", "TXN", "TRX", "CODE", "NO"
    ]

    private static func tokens(_ memo: String) -> [String] {
        let parts = memo.folding(options: .diacriticInsensitive, locale: Locale(identifier: "vi_VN"))
            .uppercased().replacingOccurrences(of: "Đ", with: "D")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var words: [String] = []
        for part in parts {
            if part.contains(where: \.isNumber) {
                while let last = words.last, referenceLabels.contains(last) { words.removeLast() }
            }
            words.append(part)
        }
        return words
    }

    public static func suggest(memo: String, categoryID: String, earlier: [Row]) -> [String]? {
        var excluded: Set<String> = [
            "CHUYEN", "TIEN", "CK", "THANH", "TOAN", "GD", "FT", "NOI", "DUNG",
            "DEN", "TU", "VND", "QUA", "TAI", "CHO", "TK", "KHOAN", "GIAO", "DICH", "ND"
        ]
        for row in earlier where row.categoryID != nil && row.categoryID != categoryID {
            excluded.formUnion(tokens(row.memo))
        }
        let words = tokens(memo).filter {
            $0.count > 1 && $0.allSatisfy(\.isLetter) && excluded.insert($0).inserted
        }
        return words.isEmpty ? nil : words
    }

    public let id: String
    public let words: Set<String>
    public let source: String
    public let direction: Direction
    public let categoryID: String

    public init(id: String, words: [String], source: String, direction: Direction, categoryID: String) {
        self.id = id
        self.words = Set(words.flatMap(Self.tokens))
        self.source = source
        self.direction = direction
        self.categoryID = categoryID
    }

    public static func categoryID(memo: String, source: String, direction: Direction, rules: [Self]) -> String? {
        match(Set(tokens(memo)), source: source, direction: direction, rules: rules)?.categoryID
    }

    private static func match(_ tokens: Set<String>, source: String, direction: Direction, rules: [Self]) -> Self? {
        var best = 0
        var winner: Self?
        for rule in rules where rule.source == source && rule.direction == direction {
            let count = rule.words.count
            guard count > 0, count >= best, rule.words.isSubset(of: tokens) else { continue }
            if count > best {
                best = count
                winner = rule
            } else if winner?.categoryID != rule.categoryID {
                winner = nil
            }
        }
        return winner
    }

    public func replacing(in rules: [Self]) -> [Self] {
        rules.filter { $0.source != source || $0.direction != direction || $0.words != words } + [self]
    }

    /// Supply earlier rows from this source, in the order used for applying the choice.
    public func backfillIndices(in earlier: [Row], rules: [Self]) -> [Int] {
        let updated = replacing(in: rules)
        return earlier.indices.filter { index in
            let row = earlier[index]
            guard row.categoryID == nil, row.direction == direction else { return false }
            let tokens = Set(Self.tokens(row.memo))
            let winner = Self.match(tokens, source: source, direction: direction, rules: updated)
            return winner?.words.count == words.count && words.isSubset(of: tokens)
        }
    }
}
