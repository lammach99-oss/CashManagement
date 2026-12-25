import Foundation

public struct LedgerQuery: Equatable {
    public enum Kind: Hashable { case all, outgoing, incoming, needsAttention }
    public enum Category: Hashable { case any, id(String), uncategorized }

    public var kind: Kind
    public var category: Category
    public var text: String {
        didSet { prepareSearch() }
    }
    private static let locale = Locale(identifier: "vi_VN")
    private var normalized = ""
    private var digits: String?

    public init(text: String = "", kind: Kind = .all, category: Category = .any) {
        self.text = text
        self.kind = kind
        self.category = category
        prepareSearch()
    }

    public var isSearching: Bool { !normalized.isEmpty }
    public var isActive: Bool { isSearching || kind != .all || category != .any }

    public func matches<ID>(_ row: LedgerRow<ID>, hidingAmounts hidden: Bool) -> Bool {
        switch kind {
        case .all: break
        case .outgoing: guard row.direction == .outgoing else { return false }
        case .incoming: guard row.direction == .incoming else { return false }
        case .needsAttention: guard row.needsAttention else { return false }
        }
        switch category {
        case .any: break
        case .id(let id): guard row.categoryID == id else { return false }
        case .uncategorized: guard row.categoryID == nil && row.isCounted else { return false }
        }
        guard isSearching else { return true }
        return row.matches(normalized: normalized, digits: digits, hidingAmounts: hidden)
    }

    public static func normalizeForSearch(_ text: String) -> String {
        // Unicode diacritic folding keeps Vietnamese 'đ', so fold it explicitly.
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            .replacingOccurrences(of: "đ", with: "d")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private mutating func prepareSearch() {
        normalized = Self.normalizeForSearch(text)
        var number = ""
        for scalar in normalized.unicodeScalars {
            if scalar.value >= 48 && scalar.value <= 57 {
                number.unicodeScalars.append(scalar)
            } else if !"., \u{00A0}₫+-−".unicodeScalars.contains(scalar) {
                digits = nil
                return
            }
        }
        digits = number.isEmpty ? nil : number
    }
}

extension LedgerRow {
    fileprivate func matches(normalized: String, digits: String?, hidingAmounts hidden: Bool) -> Bool {
        if !hidden, let digits, let amount, String(amount).contains(digits) { return true }
        func contains(_ value: String?) -> Bool {
            guard let value, !value.isEmpty else { return false }
            return LedgerQuery.normalizeForSearch(value).contains(normalized)
        }
        return contains(trimmedMemo(hidingAmounts: hidden)) || contains(trimmedTitle(hidingAmounts: hidden))
            || contains(sourceName) || contains(categoryName) || contains(cardName) || contains(otherCardName)
            || contains(creditName) || contains(transferCaption)
    }
}
