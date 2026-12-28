import Foundation

public enum DuplicateBlocker: LocalizedError, Equatable {
    case category, credit, move, unmatched

    public var errorDescription: String? {
        switch self {
        case .category: return "Hãy bỏ danh mục đã chọn trước."
        case .credit: return "Hãy bỏ liên kết với khoản tín dụng trước."
        case .move: return "Hãy bỏ đánh dấu chuyển giữa các thẻ trước."
        case .unmatched: return "Không còn giao dịch trùng. Hãy kiểm tra lại giao dịch này."
        }
    }
}

/// A snapshot of the ledger. Apply to a copy for a preview or commit its changed rows together.
public struct Posting<ID: Hashable & Comparable> {
    public struct Card {
        public let id: ID
        public let role: WalletRole?
        public let typed: Int64
        public let updatedAt: Date?
        public let selectable: Bool

        public init(id: ID, role: WalletRole? = nil, typed: Int64 = 0, updatedAt: Date? = nil,
                    selectable: Bool = true) {
            self.id = id
            self.role = role
            self.typed = typed
            self.updatedAt = updatedAt
            self.selectable = selectable
        }

        public func wallet<S: Sequence>(_ rows: S, bank: BankBalance?) -> WalletBalance where S.Element == Row {
            let automatic = role == .automatic
            return WalletBalance(typed: typed, updatedAt: updatedAt, bank: automatic ? bank : nil,
                                 entries: rows.compactMap { row in
                guard !row.possibleDuplicate, let (date, delta) = row.posting(on: id) else { return nil }
                return (WalletBalance.postingDate(date, coveredAt: automatic ? row.coveredAt : nil), delta)
            })
        }
    }

    public struct Link: Equatable {
        public let id: String
        public let kind: CreditKind
        let spending: Bool
        let category: SpendingCategory?

        public init(_ id: String, kind: CreditKind, spending: Bool = false, category: SpendingCategory? = nil) {
            self.id = id
            self.kind = kind
            self.spending = spending
            self.category = category
        }
    }

    public struct Row: Equatable {
        public let id: ID
        public var syncID: String?
        public var date: Date
        public var amount: Int64
        public var direction: Direction
        public var notice: BankNotice?
        public var balance: Int64?
        public var account: String?
        public var arrivedAt: Date?
        public var group: String?
        public var countedByUser = false
        public var matchesEntry = false
        public var isHistoryOnly = false
        public var isDetachedCardEntry = false
        public var possibleDuplicate = false
        public var categoryID: String?
        public var categoryName: String?

        // MoMo has no balance-based repeat chains. Its singleton key can preserve the
        // rule assignment across sync without mistaking a later hand selection for it.
        public var categoryFromRule: Bool {
            get { group == learnedGroup && learnedGroup != nil }
            set {
                if newValue, let learnedGroup { group = learnedGroup }
                else if self.categoryFromRule { group = key }
            }
        }

        private var learnedGroup: String? {
            guard notice?.source == .momo, direction == .outgoing, let categoryID else { return nil }
            return "rule:\(key):\(categoryID)"
        }

        public var creditID: String?
        public var creditKind: CreditKind?
        public var creditAt: Date?
        public var isOpening = false
        public var transfer: Transfer?
        public var card: ID?
        public var enteredAt: Date?
        public var coveredAt: Date?
        public var delta: Int64 = 0
        public var otherCard: ID?
        public var otherEnteredAt: Date?
        public var joinID: String?

        public init(id: ID, date: Date, amount: Int64, direction: Direction) {
            self.id = id
            self.date = date
            self.amount = amount
            self.direction = direction
        }

        public var reading: BalanceReading? {
            guard notice?.source.profile.feedsAutomatic == true, let balance,
                  !possibleDuplicate || matchesEntry else { return nil }
            return BalanceReading(account: account, balance: balance, date: date,
                                  amount: direction == .incoming ? amount : -amount)
        }

        public var item: LedgerItem<ID> {
            LedgerItem(id: id, date: date, direction: direction, amount: amount, needsReview: false,
                       possibleDuplicate: possibleDuplicate, categoryID: categoryID,
                       transfer: transfer, creditKind: creditKind)
        }

        public func releasesHold(from previous: Row) -> Bool {
            previous.possibleDuplicate && !possibleDuplicate
        }

        public var duplicateBlocker: DuplicateBlocker? {
            guard !possibleDuplicate else { return nil }
            if transfer == .betweenCards { return .move }
            if creditID != nil || creditKind != nil { return .credit }
            if hasManualCategory { return .category }
            return .unmatched
        }

        public func posting(on id: ID) -> (Date, Int64)? {
            guard !isHistoryOnly else { return nil }
            // A confirmed pair keeps the bank's posting date, even across a typed wallet balance.
            if joinID != nil && notice?.source == .momo { return nil }
            if id == card, let enteredAt { return (enteredAt, delta) }
            if id == otherCard, let otherEnteredAt {
                return (otherEnteredAt, direction == .outgoing ? amount : -amount)
            }
            return nil
        }

        fileprivate mutating func classify(_ link: Link) throws {
            guard let move = Transfer.move(for: link.kind, direction: direction) else { throw Failure.invalidMove }
            let spending = move.isSpending(for: link.kind, paymentsAreSpending: link.spending)
            creditID = link.id
            creditKind = link.kind
            transfer = spending ? nil : move
            categoryID = spending ? link.category?.id : nil
            categoryName = spending ? link.category?.name : nil
        }

        fileprivate mutating func clearInheritedPosting() {
            guard notice?.source.profile.carriesBalance == true else { return }
            card = nil
            enteredAt = nil
            coveredAt = nil
            delta = 0
        }

        private var hasManualCategory: Bool {
            !categoryFromRule && (categoryID != nil || categoryName != nil)
        }

        fileprivate var hasUserChoice: Bool {
            countedByUser || creditID != nil || creditKind != nil || hasManualCategory
        }

        fileprivate var canJoin: Bool {
            guard creditID == nil, joinID == nil, transfer == nil || transfer == .betweenCards else { return false }
            if !possibleDuplicate { return true }
            return !matchesEntry && notice?.source == .momo && transaction?.walletEvent != nil
        }

        fileprivate var transaction: Transaction? {
            guard let notice, case let .parsed(tx) = BankParser.parse(notice),
                  tx.direction == direction, tx.amount == amount else { return nil }
            return tx
        }

        fileprivate var key: String { syncID ?? String(describing: id) }

        fileprivate static func ordered(_ a: Self, _ b: Self) -> Bool {
            if a.syncID == b.syncID { return a.id < b.id }
            return (a.syncID ?? "") < (b.syncID ?? "")
        }
    }

    public enum Change {
        // A receipt or a completed notice posts at its payment time, so a later balance already covers it.
        case entry(Row, payment: Link? = nil, atPayment: Bool = false)
        case notice(Row)
        case notices([Row])
        case delete(ID)
        case link(ID, Link?)
        case removeCredit(String)
        case reclassify(Link)
        case count(ID, Bool)
        case mark(ID, other: ID)
        case unmark(ID)
        case join(ID, ID)
        case rebuild
    }

    public enum Failure: Error { case invalidMove, invalidAmount, unavailable, insufficientFunds }
    public enum Warning: Equatable {
        case duplicate(ID)
        case notEnough(ID, Int64)
    }

    public private(set) var rows: [ID: Row]
    public private(set) var warnings: [Warning] = []
    public private(set) var preview: WalletPreview?
    let cards: [ID: Card]
    private let confirmedSender: (String) -> Bool
    private let creditBalances: [String: (typed: Int64, date: Date)]

    public init(rows: [Row] = [], cards: [Card] = [], creditBalances: [String: (typed: Int64, date: Date)] = [:],
                confirmedSenders: Set<String> = []) {
        self.init(rows: rows, cards: cards, creditBalances: creditBalances, confirmedSender: confirmedSenders.contains)
    }

    public init(rows: [Row], cards: [Card], creditBalances: [String: (typed: Int64, date: Date)],
                confirmedSender: @escaping (String) -> Bool) {
        self.confirmedSender = confirmedSender
        self.rows = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        self.cards = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        self.creditBalances = creditBalances
    }

    public static func bankBalance<S: Sequence>(_ rows: S) -> BankBalance? where S.Element == Row {
        // Equal timestamps must choose the same reading in a preview and after a fetch.
        let candidates = rows.filter { $0.reading != nil }.sorted(by: Row.ordered)
        return Portfolio.bankBalance(candidates.compactMap(\.reading))
    }

    public static func bankDays(_ rows: [Row], calendar: Calendar) -> [BankBalance] {
        Portfolio.bankDays(rows.sorted(by: Row.ordered).compactMap(\.reading), calendar: calendar)
    }

    public var bank: BankBalance? { Self.bankBalance(rows.values) }

    public func wallet(_ id: ID) -> WalletBalance? {
        guard let card = cards[id] else { return nil }
        return card.wallet(rows.values, bank: card.role == .automatic ? bank : nil)
    }

    public func wouldCountAfterCategory(_ categoryID: String?, id: ID, now: Date) throws -> Bool {
        guard let categoryID, var row = rows[id], row.possibleDuplicate,
              row.notice?.source == .momo, row.direction == .outgoing else { return false }
        var preview = self
        row.categoryFromRule = false
        row.categoryID = categoryID
        preview.rows[id] = row
        try preview.apply(.rebuild, now: now)
        return preview.rows[id]?.item.isCounted == true
    }

    public mutating func apply(_ change: Change, now: Date) throws {
        var next = self
        next.warnings = []
        next.preview = nil
        try next.update(change, before: self, now: now)
        self = next
    }

    private mutating func update(_ change: Change, before: Self, now: Date) throws {
        var affected = Set<ID>()
        var rebuilding = false
        var incomingNotices = [Row]()
        var deleting: Row?
        var proposed: ID?
        var paid = false
        func put(_ row: Row) {
            affected.insert(row.id)
            rows[row.id] = row
        }
        func putMove(_ row: Row) {
            if let group = row.group {
                for var peer in before.rows.values
                    where peer.group == group && peer.otherCard == nil && peer.otherEnteredAt != nil {
                    peer.otherEnteredAt = nil
                    put(peer)
                }
            }
            put(row)
        }
        switch change {
        case .entry(var row, let payment, let atPayment):
            paid = atPayment
            guard row.notice == nil, (1...Portfolio.maximumAmount).contains(row.amount) else {
                throw Failure.invalidAmount
            }
            let old = rows[row.id]
            try prepare(&row, old: old, payment: payment, atPayment: atPayment, now: now)
            if let old, old.notice == nil {
                let samePayment = old.amount == row.amount && old.direction == row.direction &&
                    old.card == row.card && old.otherCard == row.otherCard && old.creditID == row.creditID
                row.possibleDuplicate = samePayment && old.possibleDuplicate
                row.countedByUser = samePayment && old.countedByUser
                // A replacement must be confirmed even if no bank notice matches its new amount.
                if old.possibleDuplicate && !samePayment { warnings.append(.duplicate(old.id)) }
            }
            put(row)
            if !row.isHistoryOnly { proposed = row.id }
        case .notice(let row):
            incomingNotices = [row]
        case .notices(let batch):
            incomingNotices = batch
        case .delete(let id):
            guard let row = rows[id] else { return }
            if row.isHistoryOnly {
                rows.removeValue(forKey: id)
                return
            }
            deleting = row
            affected.insert(id)
        case .link(let id, let link):
            guard var row = rows[id], row.notice != nil, row.transfer != .betweenCards else { throw Failure.invalidMove }
            if let link {
                if row.creditID == link.id { return }
                try row.classify(link)
            } else {
                row.creditID = nil
                row.creditKind = nil
                row.transfer = nil
                row.clearInheritedPosting()
            }
            row.creditAt = nil
            row.isOpening = false
            put(row)
        case .removeCredit(let id):
            for var row in before.rows.values where row.creditID == id {
                if row.item.isRefund, row.categoryID == nil {
                    let refund = Categories.builtIn.first { $0.id == "hoan-tien" }
                    row.categoryID = refund?.id
                    row.categoryName = refund?.name
                }
                row.isDetachedCardEntry = !DuplicateRule.canMatch(credit: row.creditKind, transfer: row.transfer)
                row.creditKind = nil
                row.creditID = nil
                row.creditAt = nil
                put(row)
            }
        case .reclassify(let link):
            for var row in before.rows.values where row.creditID == link.id && row.direction == .outgoing {
                try row.classify(link)
                put(row)
            }
        case .count(let id, let counted):
            guard var row = rows[id], (counted ? row.possibleDuplicate : row.countedByUser) else { return }
            if row.notice == nil {
                row.countedByUser = counted
                row.possibleDuplicate = !counted
                row.coveredAt = nil
                put(row)
                break
            }
            // On undo, reconsider the group's temporary match in arrival order.
            if !counted, let group = row.group {
                for var peer in before.rows.values where peer.group == group && peer.matchesEntry {
                    peer.matchesEntry = false
                    put(peer)
                }
            }
            row.countedByUser = counted
            put(row)
        case .mark(let id, let other):
            guard rows[id]?.possibleDuplicate == false else { throw Failure.invalidMove }
            let row = try marked(id, other: other)
            if row.direction == .incoming, let source = cards[other], source.role != .automatic {
                let wallet = source.wallet(rows.values.filter { $0.id != id }, bank: nil)
                if row.date > wallet.anchor && wallet.amount < row.amount { throw Failure.insufficientFunds }
            }
            putMove(row)
        case .unmark(let id):
            guard let row = rows[id], row.notice != nil, row.transfer == .betweenCards else { throw Failure.invalidMove }
            for var part in before.rows.values where part.id == id || (row.joinID != nil && part.joinID == row.joinID) {
                part.transfer = nil
                part.otherCard = nil
                // With no other card this timestamp never posts, but remembers the user's undo after reload.
                part.otherEnteredAt = part.otherEnteredAt ?? part.date
                part.joinID = nil
                put(part)
            }
        case .join(let id, let peer):
            guard suggestions(for: id).contains(peer), let a = rows[id], let b = rows[peer],
                  let first = a.notice, let second = b.notice,
                  let left = card(for: first.source), let right = card(for: second.source) else { throw Failure.invalidMove }
            var x = try marked(id, other: right.id)
            var y = try marked(peer, other: left.id)
            x.joinID = first.source == .momo ? a.key : b.key
            y.joinID = x.joinID
            putMove(x)
            putMove(y)
        case .rebuild:
            rebuilding = true
            affected = Set(rows.keys)
        }

        for var row in incomingNotices {
            guard let source = row.notice?.source, row.amount > 0 else { throw Failure.unavailable }
            guard rows[row.id] == nil else { continue }
            if !source.profile.carriesBalance, let card = self.card(for: source), card.selectable {
                row.card = card.id
                row.enteredAt = row.arrivedAt ?? row.date
                row.delta = row.direction == .incoming ? row.amount : -row.amount
            }
            put(row)
        }

        var directions = [Int64: Set<Direction>]()
        for id in affected {
            for case let row? in [before.rows[id], rows[id]] where !row.isHistoryOnly {
                directions[row.amount, default: []].insert(row.direction)
                if row.transfer == .betweenCards { directions[row.amount] = [.outgoing, .incoming] }
            }
        }
        let groups = Dictionary(grouping: rows.values.filter { directions[$0.amount] != nil }, by: \.amount)
        for (amount, group) in groups {
            let removed = deleting?.amount == amount ? deleting : nil
            let transactions = Dictionary(uniqueKeysWithValues: group.compactMap { row -> (ID, Transaction)? in
                row.transaction.map { (row.id, $0) }
            })
            dissolveOrphans(group, removing: removed, transactions: transactions)
            let ordered = group.compactMap { rows[$0.id] }.sorted(by: Row.ordered)
            // Reconcile bank credits before matching the corresponding MoMo debits.
            if directions[amount]?.contains(.incoming) == true || group.contains(where: { $0.joinID != nil }) {
                match(ordered, direction: .incoming, removing: removed, proposed: proposed,
                      transactions: transactions, rebuilding: rebuilding)
            }
            if directions[amount]?.contains(.outgoing) == true ||
                ordered.contains(where: { $0.notice?.source == .momo && $0.direction == .outgoing }) {
                match(ordered, direction: .outgoing, removing: removed, proposed: proposed,
                      transactions: transactions, rebuilding: rebuilding)
            }
            if let removed { rows.removeValue(forKey: removed.id) }
            pairCountedTopUps(ordered, transactions: transactions)
        }
        if let id = proposed, var row = rows[id] {
            try post(&row, before: before, atPayment: paid, now: now)
            rows[id] = row
        }
    }

    private mutating func dissolveOrphans(_ group: [Row], removing deleted: Row?, transactions: [ID: Transaction]) {
        let joined = group.filter { $0.joinID != nil && $0.id != deleted?.id }
        for (key, parts) in Dictionary(grouping: joined, by: \.joinID) {
            if parts.count == 2, parts.allSatisfy({ $0.transfer == .betweenCards && $0.notice != nil }),
               parts[0].notice?.source != parts[1].notice?.source, parts[0].direction != parts[1].direction { continue }
            for var part in parts {
                // A promoted copy inherits the same bank leg, including its confirmed join.
                if let deleted, deleted.joinID == key, let chain = deleted.group,
                   group.contains(where: { $0.id != deleted.id && $0.group == chain && !$0.countedByUser }) { continue }
                part.joinID = nil
                if part.notice?.source == .momo, transactions[part.id] != nil {
                    part.transfer = nil
                    part.otherCard = nil
                    part.otherEnteredAt = nil
                } else if part.notice?.source == .techcombank,
                          let hand = group.first(where: { $0.notice == nil && $0.key == key }),
                          hand.direction != part.direction, hand.card == part.otherCard,
                          !hand.countedByUser, hand.transfer == nil {
                    // A hand completion replaced the exact MoMo side. Keep it available to count separately.
                    rows[hand.id]?.possibleDuplicate = true
                }
                rows[part.id] = part
            }
        }
    }

    private mutating func pairCountedTopUps(_ group: [Row], transactions: [ID: Transaction]) {
        let receipts = group.compactMap { rows[$0.id] }.filter {
            $0.countedByUser && $0.joinID == nil && $0.otherEnteredAt == nil && $0.transfer == nil &&
            $0.creditID == nil && transactions[$0.id]?.walletEvent == .momoTopUp
        }
        guard !receipts.isEmpty, let bank = card(for: .techcombank), bank.selectable,
              let cash = card(for: .momo), cash.selectable else { return }
        let deposits = group.compactMap { rows[$0.id] }.filter {
            $0.joinID == nil && (!$0.possibleDuplicate || $0.matchesEntry) && $0.transfer == .betweenCards &&
            $0.otherCard == cash.id && transactions[$0.id]?.walletEvent == .bankTopUp
        }
        var pairs: [(gap: TimeInterval, bank: ID, receipt: ID)] = []
        for debit in deposits {
            for receipt in receipts {
                let gap = abs(debit.date.timeIntervalSince(receipt.date))
                if gap <= DuplicateRule.manualWindow { pairs.append((gap, debit.id, receipt.id)) }
            }
        }
        for pair in pairs.sorted(by: { $0.gap < $1.gap }) {
            guard let receipt = rows[pair.receipt], receipt.joinID == nil, rows[pair.bank]?.joinID == nil else { continue }
            rows[pair.bank]?.joinID = receipt.key
            rows[receipt.id]?.joinID = receipt.key
            rows[receipt.id]?.transfer = .betweenCards
            rows[receipt.id]?.otherCard = bank.id
            rows[receipt.id]?.otherEnteredAt = receipt.date
        }
    }

    public func momoSender(for id: ID) -> String? {
        guard let row = rows[id], row.transfer == .betweenCards else { return nil }
        let bank = row.notice?.source == .techcombank ? row : rows.values.first {
            row.joinID != nil && $0.joinID == row.joinID && $0.notice?.source == .techcombank
        }
        guard let bank, let other = bank.otherCard, cards[other]?.role == .cash else { return nil }
        return bank.transaction?.momoSenderPhone
    }

    private func card(for source: BankSource) -> Card? {
        cards.values.first { $0.role == source.profile.wallet }
    }

    public func suggestions(for id: ID) -> [ID] {
        guard let row = rows[id], let source = row.notice?.source, let own = card(for: source),
              row.canJoin else { return [] }
        return rows.values.filter { peer in
            guard let other = peer.notice?.source, let card = self.card(for: other),
                  card.id != own.id, own.selectable, card.selectable,
                  peer.canJoin,
                  peer.amount == row.amount, peer.direction != row.direction,
                  row.otherCard == nil || row.otherCard == card.id,
                  peer.otherCard == nil || peer.otherCard == own.id else { return false }
            return abs(peer.date.timeIntervalSince(row.date)) <= DuplicateRule.window
        }.sorted(by: Row.ordered).map(\.id)
    }

    private func marked(_ id: ID, other: ID) throws -> Row {
        guard var row = rows[id], let source = row.notice?.source, let own = card(for: source),
              own.id != other, cards[other]?.selectable == true, own.selectable,
              row.canJoin else { throw Failure.invalidMove }
        row.clearInheritedPosting()
        guard row.card != other else { throw Failure.invalidMove }
        row.transfer = .betweenCards
        row.otherCard = other
        row.otherEnteredAt = row.date
        return row
    }

    private func postingTime(_ recorded: Date?, of row: Row, old: Row?, atPayment: Bool, now: Date) -> Date {
        if let recorded, !atPayment || old?.date == row.date { return recorded }
        return atPayment ? row.date : now
    }

    private func prepare(_ row: inout Row, old: Row?, payment: Link?, atPayment: Bool, now: Date) throws {
        if let card = row.card, cards[card]?.selectable != true {
            guard let old, old.card == card, old.amount == row.amount, old.direction == row.direction,
                  old.otherCard == row.otherCard else { throw Failure.unavailable }
        }
        if old?.isHistoryOnly == true || row.isHistoryOnly {
            if let old, old.card != row.card { throw Failure.invalidMove }
            guard row.otherCard == nil, row.transfer == nil, payment == nil, row.creditID == nil else {
                throw Failure.invalidMove
            }
            row.isHistoryOnly = true
            row.enteredAt = nil
            row.coveredAt = nil
            row.delta = 0
            return
        }
        let locked = old?.transfer != nil || (old?.creditKind != nil && old?.creditKind != .card)
        if let target = row.otherCard {
            guard old?.creditID == nil else { throw Failure.invalidMove }
            guard let source = row.card, source != target, cards[target]?.selectable == true,
                  row.direction == .outgoing, row.creditID == nil, payment == nil,
                  !locked || old?.transfer == .betweenCards else { throw Failure.invalidMove }
            row.transfer = .betweenCards
            row.categoryID = old?.categoryID
            row.categoryName = old?.categoryName
            row.otherEnteredAt = postingTime(old?.otherCard == target ? old?.otherEnteredAt : nil, of: row, old: old,
                                             atPayment: atPayment, now: now)
        } else if let old, locked {
            guard old.transfer != .betweenCards, old.direction == row.direction, row.creditID == nil else {
                throw Failure.invalidMove
            }
            row.transfer = old.transfer
            row.creditID = old.creditID
            row.creditKind = old.creditKind
            row.creditAt = old.creditAt
            row.isOpening = old.isOpening
            if old.transfer != nil {
                row.categoryID = old.categoryID
                row.categoryName = old.categoryName
            }
        } else if let payment {
            guard row.creditID == nil else { throw Failure.invalidMove }
            try row.classify(payment)
            row.creditAt = now
        } else if let id = row.creditID {
            guard row.creditKind == .card, row.card == nil else { throw Failure.invalidMove }
            row.creditAt = postingTime(old?.creditID == id ? old?.creditAt : nil, of: row, old: old,
                                       atPayment: atPayment, now: now)
        }
        row.isDetachedCardEntry = old?.isDetachedCardEntry == true && row.card == nil && row.creditID == nil
        row.coveredAt = nil
    }

    private func role(_ row: Row, _ direction: Direction) -> WalletRole? {
        let id = row.direction == direction ? row.card : row.otherCard
        return id.flatMap { cards[$0]?.role }
    }

    private mutating func match(_ group: [Row], direction: Direction, removing deleted: Row?,
                                proposed: ID?, transactions: [ID: Transaction], rebuilding: Bool) {
        let manual = group.filter { row in
            guard row.notice == nil, !row.isHistoryOnly, !row.isDetachedCardEntry,
                  !row.possibleDuplicate || row.countedByUser,
                  DuplicateRule.canMatch(credit: row.creditKind, transfer: row.transfer) else {
                return false
            }
            return row.transfer == .betweenCards ? role(row, direction) != nil : row.direction == direction
        }
        let notices = group.filter { $0.notice != nil && $0.direction == direction }
        let cash = card(for: .momo)
        let canMark = !rebuilding && cash?.selectable == true && card(for: .techcombank)?.selectable == true
        let cashDebits = direction == .outgoing ? group.compactMap { item -> (date: Date, account: String?)? in
            guard item.id != deleted?.id, let bank = rows[item.id], bank.direction == .incoming,
                  bank.notice?.source == .techcombank, !bank.possibleDuplicate, bank.joinID == nil,
                  bank.transfer == .betweenCards, let other = bank.otherCard, cards[other]?.role == .cash,
                  let tx = transactions[item.id], tx.momoSenderPhone != nil else { return nil }
            return (bank.date, bank.account ?? tx.accountLast4)
        }.sorted { $0.date < $1.date } : []
        let banks = notices.compactMap { row -> DuplicateRule.Bank? in
            guard let input = row.notice else { return nil }
            let notice = BankNotice(source: input.source, title: input.title, subtitle: input.subtitle,
                                    body: input.body, receivedAt: row.date)
            let tx = transactions[row.id]
            let topUp = tx?.walletEvent == .bankTopUp &&
                (row.otherCard.map { cards[$0]?.role == .cash } ?? (canMark && !row.hasUserChoice && row.transfer == nil))
            return .init(notice, balance: row.balance, group: row.group, arrivedAt: row.arrivedAt,
                         countedByUser: row.countedByUser,
                         legacyRepeat: row.group == nil && row.possibleDuplicate && !row.matchesEntry,
                         creditID: row.creditID, hasTransfer: row.transfer != nil,
                         matchesEntry: row.matchesEntry, isMove: row.transfer == .betweenCards, key: row.key,
                         transaction: tx, bankToMoMo: topUp,
                         protected: row.hasUserChoice,
                         moveUndone: row.otherCard == nil && row.otherEnteredAt != nil && row.transfer == nil)
        }
        func inputs(_ entries: [Row]) -> [DuplicateRule.Manual] {
            entries.map { .init($0.date, creditID: $0.creditID,
                                role: $0.transfer == .betweenCards ? role($0, direction) : nil,
                                bankToMoMo: $0.transfer == .betweenCards && role($0, .outgoing) == .automatic &&
                                    role($0, .incoming) == .cash) }
        }
        var formerGroup: String?
        if let index = manual.firstIndex(where: { $0.id == deleted?.id }) {
            formerGroup = DuplicateRule.recount(banks, entries: inputs(manual), direction: direction, cashDebits: cashDebits)
                .first { $0.matchedEntry == index }?.group
        }
        let entries = manual.filter { $0.id != deleted?.id }
        let typed = inputs(entries)
        let decisions = DuplicateRule.recount(banks, entries: typed, direction: direction,
                                              cashDebits: cashDebits, deleting: notices.firstIndex { $0.id == deleted?.id })
        var coverage = [Int: Date]()
        for (i, decision) in decisions.enumerated() {
            if let index = decision.coveredEntry { coverage[index] = decision.receivedAt }
            var row = notices[i]
            guard row.id != deleted?.id else { continue }
            let released = decision.group == formerGroup && !decision.possibleDuplicate && !row.countedByUser
            let promoted = decision.inheritsLink(hasOwn: row.creditID != nil || row.transfer != nil)
            if let deleted, released || promoted {
                inherit(from: deleted, into: &row, released: released)
            }
            row.arrivedAt = row.arrivedAt ?? row.date
            row.date = decision.receivedAt
            row.group = decision.group
            if decision.moveUndone, row.joinID == nil {
                if row.transfer == .betweenCards {
                    row.transfer = nil
                    row.otherCard = nil
                }
                row.otherEnteredAt = row.otherEnteredAt ?? row.date
            }
            row.matchesEntry = decision.matchesEntry
            row.possibleDuplicate = decision.possibleDuplicate
            // Keep the covered bank move available if the typed leg is deleted on the other device.
            let coveredMove = banks[i].bankToMoMo && decision.matchedEntry.map({ typed[$0].bankToMoMo }) == true
            if canMark, let cash, row.notice?.source == .techcombank, !row.hasUserChoice,
               !row.possibleDuplicate || coveredMove, row.transfer == nil, row.otherEnteredAt == nil, row.joinID == nil,
               let tx = transactions[row.id],
               tx.walletEvent == .bankTopUp || tx.momoSenderPhone.map(confirmedSender) == true {
                row.clearInheritedPosting()
                row.transfer = .betweenCards
                row.otherCard = cash.id
            }
            if row.transfer == .betweenCards, row.notice?.source == .techcombank,
               let other = row.otherCard, cards[other]?.role == .cash, let tx = transactions[row.id],
               tx.walletEvent == .bankTopUp || tx.momoSenderPhone != nil {
                row.otherEnteredAt = row.date
            }
            rows[row.id] = row
        }
        for (index, entry) in entries.enumerated() {
            if entry.transfer != .betweenCards || role(entry, direction) == .automatic {
                rows[entry.id]?.coveredAt = coverage[index]
            }
        }

        guard let index = entries.firstIndex(where: { $0.id == proposed }) else { return }
        let entry = entries[index]
        if let card = entry.card, cards[card]?.selectable == false { return }
        // An earlier entry can shift every pair. Warn about the newly hidden row first.
        let hidden = decisions.indices.first { decisions[$0].possibleDuplicate && !notices[$0].possibleDuplicate }
        let paired = decisions.firstIndex { $0.matchedEntry == index }
        let fallback = notices.indices.filter { i in
            let row = notices[i]
            return !row.countedByUser && (!row.possibleDuplicate || row.matchesEntry) &&
                (row.transfer != .betweenCards || (entry.transfer == .betweenCards &&
                    row.otherCard == (direction == .outgoing ? entry.otherCard : entry.card))) &&
                (entry.transfer != .betweenCards || row.creditID == nil) &&
                (entry.transfer != .betweenCards || row.notice?.source.profile.wallet == role(entry, direction)) &&
                DuplicateRule.compatible(entry.creditID, row.creditID) &&
                abs(row.date.timeIntervalSince(entry.date)) <= DuplicateRule.manualWindow
        }.max { notices[$0].date < notices[$1].date }
        if let i = hidden ?? paired ?? fallback { warnings.append(.duplicate(notices[i].id)) }
    }

    private func inherit(from old: Row, into row: inout Row, released: Bool) {
        if released && old.transfer == .betweenCards { return }
        if released, old.creditID != nil, row.creditID == old.creditID {
            row.creditAt = old.creditAt
            if old.isOpening { row.isOpening = true }
        }
        if row.creditID == nil, old.creditID != nil || old.transfer != nil {
            row.creditID = old.creditID
            row.creditKind = old.creditKind
            row.creditAt = old.creditAt
            row.isOpening = old.isOpening
            row.transfer = old.transfer
            if old.card != nil {
                row.card = old.card
                row.enteredAt = old.enteredAt
                row.coveredAt = old.coveredAt
                row.delta = old.delta
            }
            row.otherCard = old.otherCard
            row.otherEnteredAt = old.otherEnteredAt
            row.joinID = old.joinID
        }
        if row.categoryID == nil, row.categoryName == nil {
            row.categoryID = old.categoryID
            row.categoryName = old.categoryName
        }
    }

    private mutating func post(_ row: inout Row, before: Self, atPayment: Bool, now: Date) throws {
        let old = before.rows[row.id]
        if let old, !old.possibleDuplicate, let id = old.card, id != row.card, let card = cards[id], card.selectable, old.delta > 0,
           let entered = old.enteredAt, let wallet = before.wallet(id), old.delta > wallet.amount,
           WalletBalance.postingDate(entered, coveredAt: card.role == .automatic ? old.coveredAt : nil) > wallet.anchor {
            warnings.append(.notEnough(id, wallet.amount))
        }
        if let id = row.creditID, row.creditKind == .card, row.transfer == nil {
            guard let balance = creditBalances[id] else { throw Failure.unavailable }
            var owed = Int128(balance.typed)
            for item in rows.values where item.creditID == id {
                let since = item.creditAt ?? item.date
                if since > balance.date, since <= now, let payment = item.item.creditEntry(for: .card, since: since) {
                    owed += Int128(payment.amount)
                }
            }
            preview = .owed(Int64(clamping: owed))
            return
        }
        guard let id = row.card, let card = cards[id] else { return }
        let reading = card.role == .automatic ? bank : nil
        if let old, old.card == id, old.amount == row.amount, old.direction == row.direction,
           old.otherCard == row.otherCard, !atPayment || old.date == row.date,
           row.possibleDuplicate || reading == nil || old.date == row.date {
            row.enteredAt = old.enteredAt
            row.delta = old.delta
            rows[row.id] = row
            if card.selectable { preview = .remaining(card.wallet(rows.values, bank: reading).amount) }
            return
        }
        let wallet = card.wallet(rows.values.filter { $0.id != row.id }, bank: reading)
        // A later bank balance remains authoritative, so editing a covered move corrects only the other card.
        let entered = postingTime(old?.card == id ? old?.enteredAt : nil, of: row, old: old, atPayment: atPayment, now: now)
        guard let result = wallet.posting(row.amount, row.direction, at: entered,
                                          coveredAt: reading == nil ? nil : row.coveredAt) else {
            throw Failure.invalidAmount
        }
        if row.transfer == .betweenCards, result.delta != -row.amount { throw Failure.insufficientFunds }
        row.enteredAt = entered
        row.delta = result.delta
        if row.possibleDuplicate {
            preview = .remaining(wallet.amount)
            return
        }
        preview = result.preview ?? (atPayment ? .remaining(wallet.amount) : nil)
        if case .missing = preview { warnings.append(.notEnough(id, wallet.amount)) }
    }
}
