import Foundation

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

        fileprivate func posting(on id: ID) -> (Date, Int64)? {
            guard !isHistoryOnly else { return nil }
            if id == card, let enteredAt { return (enteredAt, delta) }
            if id == otherCard, let otherEnteredAt, joinID == nil {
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

        fileprivate var canMark: Bool {
            creditID == nil && !possibleDuplicate && joinID == nil && (transfer == nil || transfer == .betweenCards)
        }

        fileprivate var canAutoMove: Bool {
            canMark && !countedByUser && !matchesEntry && categoryID == nil && categoryName == nil &&
                creditKind == nil && (otherEnteredAt == nil || otherCard != nil)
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
        case entry(Row, payment: Link? = nil)
        case notice(Row)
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
    private let cards: [ID: Card]
    private let creditBalances: [String: (typed: Int64, date: Date)]

    public init(rows: [Row] = [], cards: [Card] = [], creditBalances: [String: (typed: Int64, date: Date)] = [:]) {
        self.rows = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        self.cards = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        self.creditBalances = creditBalances
    }

    public static func bankBalance<S: Sequence>(_ rows: S) -> BankBalance? where S.Element == Row {
        // Equal timestamps must choose the same reading in a preview and after a fetch.
        let candidates = rows.filter { $0.reading != nil }.sorted(by: Row.ordered)
        return Portfolio.bankBalance(candidates.compactMap(\.reading))
    }

    public var bank: BankBalance? { Self.bankBalance(rows.values) }

    public func wallet(_ id: ID) -> WalletBalance? {
        guard let card = cards[id] else { return nil }
        return card.wallet(rows.values, bank: card.role == .automatic ? bank : nil)
    }

    public mutating func apply(_ change: Change, now: Date) throws {
        var next = self
        next.warnings = []
        next.preview = nil
        try next.update(change, before: self, now: now)
        // Match manual entries and duplicates before considering either side of a move.
        if case .notice(let row) = change, rows[row.id] == nil, let move = next.automaticMove(for: row.id) {
            let posted = next
            try next.update(move, before: posted, now: now, bankConfirmed: true)
        }
        self = next
    }

    private mutating func update(_ change: Change, before: Self, now: Date, bankConfirmed: Bool = false) throws {
        var affected = Set<ID>()
        var deleting: Row?
        var proposed: ID?
        func put(_ row: Row) {
            affected.insert(row.id)
            rows[row.id] = row
        }
        switch change {
        case .entry(var row, let payment):
            guard row.notice == nil, (1...Portfolio.maximumAmount).contains(row.amount) else {
                throw Failure.invalidAmount
            }
            let old = rows[row.id]
            try prepare(&row, old: old, payment: payment, now: now)
            put(row)
            if !row.isHistoryOnly { proposed = row.id }
        case .notice(var row):
            guard let source = row.notice?.source, row.amount > 0 else { throw Failure.unavailable }
            guard rows[row.id] == nil else { return }
            if !source.profile.carriesBalance, let card = self.card(for: source), card.selectable {
                row.card = card.id
                row.enteredAt = row.arrivedAt ?? row.date
                row.delta = row.direction == .incoming ? row.amount : -row.amount
            }
            put(row)
        case .delete(let id):
            guard let row = rows[id] else { return }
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
            let row = try marked(id, other: other)
            // The money has already moved, so a wallet recorded too low must not turn it into income.
            if !bankConfirmed, row.direction == .incoming, let source = cards[other], source.role != .automatic {
                let wallet = source.wallet(rows.values.filter { $0.id != id }, bank: nil)
                if row.date > wallet.anchor && wallet.amount < row.amount { throw Failure.insufficientFunds }
            }
            put(row)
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
            x.joinID = a.key
            y.joinID = a.key
            put(x)
            put(y)
        case .rebuild:
            affected = Set(rows.keys)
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
            let ordered = group.sorted(by: Row.ordered)
            let removed = deleting?.amount == amount ? deleting : nil
            for direction in [Direction.outgoing, .incoming] {
                guard directions[amount]?.contains(direction) == true else { continue }
                match(ordered, direction: direction, removing: removed, proposed: proposed)
            }
        }
        if let deleting {
            rows.removeValue(forKey: deleting.id)
            if let join = deleting.joinID {
                let remaining = rows.values.filter { $0.joinID == join }
                if remaining.count == 1, let survivor = remaining.first { rows[survivor.id]?.joinID = nil }
            }
        }
        if let id = proposed, var row = rows[id] {
            try post(&row, before: before, now: now)
            rows[id] = row
        }
    }

    private func automaticMove(for id: ID) -> Change? {
        guard let row = rows[id], row.canAutoMove, let source = row.notice?.source,
              let wallet = card(for: .momo), wallet.selectable,
              card(for: .techcombank)?.selectable == true else { return nil }
        let peers = suggestions(for: id)
        if peers.count == 1, let peer = rows[peers[0]], peer.canAutoMove, suggestions(for: peer.id) == [id] {
            let (bank, cash) = source == .momo ? (peer, row) : (row, peer)
            if cash.card == wallet.id, cash.transaction?.linksOtherWallet == true { return .join(bank.id, cash.id) }
        }
        guard source == .techcombank, let tx = row.transaction else { return nil }
        if tx.linksOtherWallet { return .mark(id, other: wallet.id) }
        guard let phone = tx.momoSenderPhone, confirmed(phone, for: row, from: wallet.id) else { return nil }
        return .mark(id, other: wallet.id)
    }

    private func confirmed(_ phone: Substring, for credit: Row, from wallet: ID) -> Bool {
        let field = "-\(phone)-"
        var latest: Date?
        var approved = false
        for row in rows.values where row.direction == .incoming && row.notice?.source == .techcombank {
            guard row.id != credit.id, row.date <= credit.date, row.date >= (latest ?? .distantPast),
                  !row.possibleDuplicate || row.otherEnteredAt != nil,
                  row.notice?.body.contains(field) == true, row.transaction?.momoSenderPhone == phone else { continue }
            // 1.6 left no timestamp on undo. Treat an unmarked credit as a veto, including on ties.
            let fromWallet = row.transfer == .betweenCards && row.otherCard == wallet
            approved = latest == row.date ? approved && fromWallet : fromWallet
            latest = row.date
        }
        guard let latest else { return false }
        return approved && latest < credit.date
    }

    private func card(for source: BankSource) -> Card? {
        cards.values.first { $0.role == source.profile.wallet }
    }

    public func suggestions(for id: ID) -> [ID] {
        guard let row = rows[id], let source = row.notice?.source, let own = card(for: source),
              row.canMark else { return [] }
        return rows.values.filter { peer in
            guard let other = peer.notice?.source, let card = self.card(for: other),
                  card.id != own.id, own.selectable, card.selectable,
                  peer.canMark,
                  peer.amount == row.amount, peer.direction != row.direction,
                  row.otherCard == nil || row.otherCard == card.id,
                  peer.otherCard == nil || peer.otherCard == own.id else { return false }
            return abs(peer.date.timeIntervalSince(row.date)) <= DuplicateRule.window
        }.sorted(by: Row.ordered).map(\.id)
    }

    private func marked(_ id: ID, other: ID) throws -> Row {
        guard var row = rows[id], let source = row.notice?.source, let own = card(for: source),
              own.id != other, cards[other]?.selectable == true, own.selectable,
              row.canMark else { throw Failure.invalidMove }
        row.clearInheritedPosting()
        guard row.card != other else { throw Failure.invalidMove }
        row.transfer = .betweenCards
        row.otherCard = other
        row.otherEnteredAt = row.date
        return row
    }

    private func prepare(_ row: inout Row, old: Row?, payment: Link?, now: Date) throws {
        if let card = row.card, cards[card]?.selectable != true {
            guard let old, old.card == card, old.amount == row.amount, old.direction == row.direction,
                  old.otherCard == row.otherCard else { throw Failure.unavailable }
        }
        if old?.isHistoryOnly == true || row.isHistoryOnly {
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
            row.otherEnteredAt = old?.otherCard == target ? old?.otherEnteredAt ?? now : now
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
            row.creditAt = old?.creditID == id ? old?.creditAt ?? now : now
        }
        row.isDetachedCardEntry = old?.isDetachedCardEntry == true && row.card == nil && row.creditID == nil
        row.coveredAt = nil
    }

    private func role(_ row: Row, _ direction: Direction) -> WalletRole? {
        let id = row.direction == direction ? row.card : row.otherCard
        return id.flatMap { cards[$0]?.role }
    }

    private mutating func match(_ group: [Row], direction: Direction, removing deleted: Row?,
                                proposed: ID?) {
        let manual = group.filter { row in
            guard row.notice == nil, !row.isHistoryOnly, !row.isDetachedCardEntry,
                  !row.possibleDuplicate || row.countedByUser,
                  DuplicateRule.canMatch(credit: row.creditKind, transfer: row.transfer) else {
                return false
            }
            return row.transfer == .betweenCards ? role(row, direction) != nil : row.direction == direction
        }
        let notices = group.filter { $0.notice != nil && $0.direction == direction }
        let banks = notices.compactMap { row -> DuplicateRule.Bank? in
            guard let input = row.notice else { return nil }
            let notice = BankNotice(source: input.source, title: input.title, subtitle: input.subtitle,
                                    body: input.body, receivedAt: row.date)
            return .init(notice, balance: row.balance, group: row.group, arrivedAt: row.arrivedAt,
                         countedByUser: row.countedByUser,
                         legacyRepeat: row.group == nil && row.possibleDuplicate && !row.matchesEntry,
                         creditID: row.creditID, hasTransfer: row.transfer != nil,
                         matchesEntry: row.matchesEntry, isMove: row.transfer == .betweenCards, key: row.key)
        }
        func inputs(_ entries: [Row]) -> [DuplicateRule.Manual] {
            entries.map { .init($0.date, creditID: $0.creditID,
                                role: $0.transfer == .betweenCards ? role($0, direction) : nil) }
        }
        var formerGroup: String?
        if let index = manual.firstIndex(where: { $0.id == deleted?.id }) {
            formerGroup = DuplicateRule.recount(banks, entries: inputs(manual), direction: direction)
                .first { $0.matchedEntry == index }?.group
        }
        let entries = manual.filter { $0.id != deleted?.id }
        let decisions = DuplicateRule.recount(banks, entries: inputs(entries), direction: direction,
                                              deleting: notices.firstIndex { $0.id == deleted?.id })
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
            row.matchesEntry = decision.matchesEntry
            row.possibleDuplicate = decision.possibleDuplicate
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
                row.transfer != .betweenCards && (entry.transfer != .betweenCards || row.creditID == nil) &&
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

    private mutating func post(_ row: inout Row, before: Self, now: Date) throws {
        let old = before.rows[row.id]
        if let old, let id = old.card, id != row.card, let card = cards[id], card.selectable, old.delta > 0,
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
           old.otherCard == row.otherCard, reading == nil || old.date == row.date {
            row.enteredAt = old.enteredAt
            row.delta = old.delta
            rows[row.id] = row
            if card.selectable { preview = .remaining(card.wallet(rows.values, bank: reading).amount) }
            return
        }
        let wallet = card.wallet(rows.values.filter { $0.id != row.id }, bank: reading)
        // A later bank balance remains authoritative, so editing a covered move corrects only the other card.
        let entered = old?.card == id ? old?.enteredAt ?? now : now
        guard let result = wallet.posting(row.amount, row.direction, at: entered,
                                          coveredAt: reading == nil ? nil : row.coveredAt) else {
            throw Failure.invalidAmount
        }
        if row.transfer == .betweenCards, result.delta != -row.amount { throw Failure.insufficientFunds }
        row.enteredAt = entered
        row.delta = result.delta
        preview = result.preview
        if case .missing = preview { warnings.append(.notEnough(id, wallet.amount)) }
    }
}
