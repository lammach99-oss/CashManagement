import Foundation

public struct LedgerDraft<ID: Hashable>: Equatable {
    public enum Card: Hashable {
        case none
        case asset(ID)
        case credit(ID)
    }

    public var direction: Direction
    public var amount: Int64?
    public var categoryID: String?
    public var content: String
    public var date: Date
    public var card: Card
    public var moveCreditID: String?
    public var targetCardID: ID?
    public var isCreditOpening: Bool
    public let syncID: String

    public init(direction: Direction = .outgoing, amount: Int64? = nil, categoryID: String? = nil,
                content: String = "", date: Date = Date(), card: Card = .none, moveCreditID: String? = nil,
                targetCardID: ID? = nil, isCreditOpening: Bool = false, syncID: String = UUID().uuidString) {
        self.direction = direction
        self.amount = amount
        self.categoryID = categoryID
        self.content = content
        self.date = date
        self.card = card
        self.moveCreditID = moveCreditID
        self.targetCardID = targetCardID
        self.isCreditOpening = isCreditOpening
        self.syncID = syncID
    }

    /// Keep the same tie-breaker when a credit form rebuilds its entry for preview and save.
    public func creditEntry(direction: Direction, amount: Int64?, card: Card, creditID: String?) -> Self {
        var entry = self
        entry.direction = direction
        entry.amount = amount
        entry.card = card
        entry.isCreditOpening = creditID == nil
        // A new credit cannot own any notice already on file.
        entry.moveCreditID = creditID ?? syncID
        return entry
    }
}

extension LedgerRow {
    public func draft(defaultCard: LedgerDraft<ID>.Card = .none, syncID: String) -> LedgerDraft<ID> {
        let card: LedgerDraft<ID>.Card
        if let creditID, creditKind == .card, transfer == nil {
            card = .credit(creditID)
        } else if isManual {
            card = cardID.map { .asset($0) } ?? .none
        } else {
            card = defaultCard
        }
        return LedgerDraft(direction: direction ?? .outgoing, amount: amount, categoryID: categoryID,
                           content: memo ?? "", date: receivedAt, card: card, targetCardID: otherCardID,
                           isCreditOpening: isCreditOpening, syncID: syncID)
    }

    public func isUnchanged(by edit: LedgerDraft<ID>) -> Bool {
        isManual && isParsed && !needsReview && draft(syncID: edit.syncID) == edit
    }
}
