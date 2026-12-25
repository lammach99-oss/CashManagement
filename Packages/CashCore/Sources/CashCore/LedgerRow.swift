import Foundation

/// Plain entry facts, including the original notice left behind after hand completion.
public struct LedgerRow<ID: Hashable>: Identifiable, Hashable {
    public let id: ID
    public var receivedAt: Date
    public var sourceName: String
    public var title = ""
    public var subtitle = ""
    public var body = ""
    public var processed = false
    public var direction: Direction?
    public var amount: Int64?
    public var balance: Int64?
    public var accountLast4: String?
    public var memo: String?
    public var reviewReason: String?
    public var syncID: String?
    public var coveredAt: Date?
    public var repeatGroup: String?
    public var matchesEntry = false
    public var countedByUser = false
    public var possibleDuplicate = false
    private var savedCategoryID: String?
    private var savedCategoryName: String?
    public var categoryID: String? {
        get { ledgerItem.categoryID }
        set { savedCategoryID = newValue }
    }
    public var categoryName: String? {
        get { ledgerItem.categoryName }
        set { savedCategoryName = newValue }
    }
    public var isManual = false
    public var cardID: ID?
    public var cardName: String?
    public var otherCardID: ID?
    public var otherCardName: String?
    public var joinID: String?
    public var creditID: ID?
    public var creditName: String?
    public var creditKind: CreditKind?
    public var isCreditOpening = false
    public var transfer: Transfer?

    public init(id: ID, receivedAt: Date, sourceName: String) {
        self.id = id
        self.receivedAt = receivedAt
        self.sourceName = sourceName
    }

    public var joined: Bool { joinID != nil }
    public var needsReview: Bool { !processed || reviewReason != nil }
    public var needsAttention: Bool { needsReview || possibleDuplicate }
    public var isParsed: Bool { amount != nil && direction != nil }
    public var isCounted: Bool { ledgerItem.isCounted }

    public var ledgerItem: LedgerItem<ID> {
        LedgerItem(id: id, date: receivedAt, direction: direction, amount: amount, needsReview: needsReview,
                   possibleDuplicate: possibleDuplicate, categoryID: savedCategoryID, transfer: transfer,
                   creditKind: creditKind, categoryName: savedCategoryName)
    }

    public func hidesUnrecognizedNotice(hidingAmounts hidden: Bool) -> Bool {
        hidden && !isManual && (needsReview || !isParsed)
    }

    public func trimmedMemo(hidingAmounts hidden: Bool) -> String? {
        guard let memo, !hidesUnrecognizedNotice(hidingAmounts: hidden) else { return nil }
        let trimmed = NoticePrivacy.text(memo, hidden: hidden, typed: isManual)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func singleLineMemo(hidingAmounts hidden: Bool) -> String? {
        guard let memo = trimmedMemo(hidingAmounts: hidden) else { return nil }
        return memo.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    func trimmedTitle(hidingAmounts hidden: Bool) -> String {
        // Hand completion replaces the memo but the title still comes from the bank.
        NoticePrivacy.text(title, hidden: hidden, typed: false, understood: isParsed && !needsReview)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var transferCaption: String? {
        guard let transfer else { return nil }
        guard let creditName, !creditName.isEmpty else { return transfer.rawValue }
        return "\(transfer.rawValue), \(creditName)"
    }

    public func rowTitle(hidingAmounts hidden: Bool) -> String {
        if hidesUnrecognizedNotice(hidingAmounts: hidden) { return trimmedTitle(hidingAmounts: hidden) }
        if let transferCaption { return transferCaption }
        if let direction, amount != nil {
            return singleLineMemo(hidingAmounts: hidden) ?? (direction == .incoming ? "Tiền vào" : "Tiền ra")
        }
        let title = trimmedTitle(hidingAmounts: hidden)
        return title.isEmpty ? "Thông báo chưa đọc được" : title
    }

    public func isSameEntry(as other: Self) -> Bool {
        undoValue == other.undoValue
    }

    private var undoValue: Self {
        // Another save can assign a sync ID or rebuild coverage and duplicate matching.
        // countedByUser is a deliberate override, so it remains part of the comparison.
        var value = self
        value.syncID = nil
        value.coveredAt = nil
        value.repeatGroup = nil
        value.matchesEntry = false
        value.possibleDuplicate = false
        return value
    }
}
