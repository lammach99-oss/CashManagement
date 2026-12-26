import Foundation

enum DuplicateRule {
    static let window: TimeInterval = 10 * 60
    static let manualWindow: TimeInterval = 24 * 60 * 60

    private static func content(_ notice: BankNotice) -> [String] {
        [notice.source.rawValue, notice.title, notice.subtitle, notice.body]
    }

    static func canMatch(credit: CreditKind?, transfer: Transfer?) -> Bool {
        credit != .card || transfer != nil
    }

    static func compatible(_ entry: String?, _ notice: String?) -> Bool {
        entry == nil || notice == nil || entry == notice
    }

    struct Manual {
        let date: Date
        let creditID: String?
        let role: WalletRole?
        let bankToMoMo: Bool

        init(_ date: Date, creditID: String? = nil, role: WalletRole? = nil, bankToMoMo: Bool = false) {
            self.bankToMoMo = bankToMoMo
            self.role = role
            self.date = date
            self.creditID = creditID
        }
    }

    struct Bank {
        let key: String
        let notice: BankNotice
        let balance: Int64?
        let group: String?
        let arrivedAt: Date
        let countedByUser: Bool
        let legacyRepeat: Bool
        let creditID: String?
        var hasTransfer: Bool
        let matchesEntry: Bool
        var isMove: Bool
        var moveUndone: Bool
        let transaction: Transaction?
        var event: Transaction.WalletEvent? { transaction?.walletEvent }
        let bankToMoMo: Bool
        let protected: Bool
        var hasLink: Bool { creditID != nil || hasTransfer || isMove }

        init(_ notice: BankNotice, balance: Int64?, group: String?,
             arrivedAt: Date? = nil, countedByUser: Bool = false, legacyRepeat: Bool = false,
             creditID: String? = nil, hasTransfer: Bool = false, matchesEntry: Bool = false,
             isMove: Bool = false, key: String? = nil, transaction: Transaction? = nil, bankToMoMo: Bool = false,
             protected: Bool = false, moveUndone: Bool = false) {
            self.moveUndone = moveUndone
            self.transaction = transaction
            self.bankToMoMo = bankToMoMo
            self.protected = protected
            self.key = key ?? String(describing: notice.receivedAt.timeIntervalSince1970)
            self.notice = notice
            self.balance = balance
            self.group = group
            self.arrivedAt = arrivedAt ?? notice.receivedAt
            self.countedByUser = countedByUser
            self.legacyRepeat = legacyRepeat
            self.creditID = creditID
            self.hasTransfer = hasTransfer
            self.matchesEntry = matchesEntry
            self.isMove = isMove
        }
    }

    struct Decision {
        let group: String
        let receivedAt: Date
        fileprivate var isRepeat: Bool
        var matchedEntry: Int?
        var matchesEntry: Bool { matchedEntry != nil }
        var coveredEntry: Int?
        fileprivate var promoted = false
        var moveUndone = false

        func inheritsLink(hasOwn: Bool) -> Bool { promoted && !hasOwn }

        var possibleDuplicate: Bool { isRepeat || matchesEntry }
    }

    // Join both kinds of links before choosing originals. A late arrival can bridge
    // stored groups, and a stored group can span a deleted neighbour.
    private static func chains(_ banks: [Bank]) -> [[Int]] {
        let order = banks.indices.sorted { banks[$0].arrivedAt < banks[$1].arrivedAt }
        var parent = Array(banks.indices)
        func root(_ index: Int) -> Int {
            var i = index
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        var stored = [String: Int]()
        var previous = [[String]: Int]()
        var deposits = [String: Int]()
        for i in order {
            let bank = banks[i]
            if let group = bank.group, let last = stored.updateValue(i, forKey: group) {
                parent[i] = root(last)
            }
            // The transaction number and timestamp identify a replay even without a balance.
            if bank.event == .bankTopUp, let memo = bank.transaction?.description {
                if let last = deposits.updateValue(i, forKey: memo) {
                    let a = root(i), b = root(last)
                    parent[a] = b
                }
                continue
            }
            guard bank.balance != nil else { continue }
            if let last = previous.updateValue(i, forKey: content(bank.notice)),
               // A 1.2 flag can be the only surviving evidence of a deleted neighbour.
               bank.legacyRepeat || bank.arrivedAt.timeIntervalSince(banks[last].arrivedAt) <= window {
                let a = root(i), b = root(last)
                parent[a] = b
            }
        }
        return Array(Dictionary(grouping: order, by: root).values)
    }

    /// One amount and direction. Deleted and user-counted rows link repeats but never match entries.
    static func recount(_ banks: [Bank], entries: [Manual], direction: Direction = .outgoing,
                        cashDebits: [(date: Date, account: String?)] = [], deleting: Int? = nil) -> [Decision] {
        var banks = banks
        var result = banks.map { Decision(group: "", receivedAt: $0.notice.receivedAt, isRepeat: false) }
        var originals = [Int]()
        var priorMatches = [Int: (index: Int, fallback: Decision)]()
        for members in chains(banks) {
            let group = members.compactMap { banks[$0].group }.first ?? banks[members[0]].key
            guard let first = members.map({ banks[$0].notice.receivedAt }).min() else { continue }
            // A copy may already have been marked on another device before the undo arrived.
            if members.contains(where: { banks[$0].moveUndone }) {
                for i in members {
                    banks[i].moveUndone = true
                    if banks[i].isMove {
                        banks[i].isMove = false
                        banks[i].hasTransfer = false
                    }
                }
            }
            // Explicit links win. A previous manual match only matters if it survives this recount.
            let eligible = members.filter { !banks[$0].countedByUser }
            func owner(excluding removed: Int?) -> Int? {
                eligible.first { $0 != removed && banks[$0].hasLink } ?? eligible.first { $0 != removed }
            }
            let original = owner(excluding: deleting)
            // Keep the earliest reading on the first survivor even if overridden.
            // A temporary original displaced by a delayed notice reverts to its arrival.
            let survivor = members.first { $0 != deleting }
            for i in members {
                let date = i == original || i == survivor ? first : banks[i].arrivedAt
                result[i] = Decision(group: group, receivedAt: date, isRepeat: i != original && !banks[i].countedByUser)
            }
            if let original {
                result[original].promoted = deleting != nil && owner(excluding: nil) == deleting
                if !banks[original].hasLink, !result[original].promoted,
                   let prior = eligible.first(where: { $0 != deleting && banks[$0].matchesEntry }), prior != original {
                    let date = original == survivor ? first : banks[original].arrivedAt
                    priorMatches[original] = (prior, Decision(group: group, receivedAt: date, isRepeat: true))
                }
                originals.append(original)
            }
        }

        // A successor may have inherited an earlier date. Keep blocked entries
        // available to later notices until they fall outside the time window.
        originals.sort {
            let a = result[$0].receivedAt, b = result[$1].receivedAt
            return a == b ? $0 < $1 : a < b
        }
        // Pair each cross-source payment once. Keep the balance-bearing original,
        // regardless of arrival order. These are not permanent same-content chains.
        func isMove(_ i: Int) -> Bool {
            if banks[i].isMove { return true }
            guard let deleting, banks[deleting].isMove else { return false }
            return result[i].inheritsLink(hasOwn: banks[i].creditID != nil || banks[i].hasTransfer)
        }
        var debits = Dictionary(grouping: cashDebits.reversed(), by: { $0.account })
        for i in originals where !isMove(i) {
            let bank = banks[i]
            if bank.event == .momoTopUp {
                // A top-up belongs to the bank even when its notice is missing or hours late.
                result[i].isRepeat = true
            } else if case let .sentToBank(account)? = bank.event, !bank.protected, !bank.hasLink {
                let date = result[i].receivedAt
                let keys = account == nil ? debits.keys.sorted { ($0 ?? "") < ($1 ?? "") } : [account, nil]
                for key in keys {
                    while let oldest = debits[key]?.last, date.timeIntervalSince(oldest.date) > window {
                        debits[key]?.removeLast()
                    }
                    if let next = debits[key]?.last, next.date.timeIntervalSince(date) <= window {
                        debits[key]?.removeLast()
                        result[i].isRepeat = true
                        break
                    }
                }
            }
        }
        // Both lists are chronological. Each funding debit is visited at most once.
        var cursor = 0
        for i in originals where direction == .outgoing {
            guard !result[i].isRepeat, !banks[i].protected, !banks[i].hasLink, !isMove(i),
                  let source = banks[i].notice.source.profile.mayRepeat else { continue }
            let date = result[i].receivedAt
            while cursor < originals.count {
                let j = originals[cursor]
                if result[j].receivedAt.timeIntervalSince(date) > window { break }
                cursor += 1
                guard banks[j].notice.source == source, !isMove(j),
                      !banks[j].bankToMoMo || banks[j].moveUndone,
                      date.timeIntervalSince(result[j].receivedAt) <= window else { continue }
                result[i].isRepeat = true
                break
            }
        }
        let order = entries.indices.sorted { entries[$0].date < entries[$1].date }
        var used = Set<Int>()
        var start = 0
        for i in originals where !result[i].isRepeat {
            let move = isMove(i)
            if move && !banks[i].bankToMoMo { continue }
            let date = result[i].receivedAt
            while start < order.count && (used.contains(order[start]) ||
                date.timeIntervalSince(entries[order[start]].date) > manualWindow) { start += 1 }
            var creditID = banks[i].creditID
            if let deleting, result[i].inheritsLink(hasOwn: creditID != nil || banks[i].hasTransfer) {
                creditID = banks[deleting].creditID
            }
            for j in order.dropFirst(start) {
                if entries[j].date.timeIntervalSince(date) > manualWindow { break }
                if (move || (banks[i].bankToMoMo && entries[j].role != nil)) && !entries[j].bankToMoMo { continue }
                if let role = entries[j].role, creditID != nil || role != banks[i].notice.source.profile.wallet { continue }
                guard !used.contains(j), compatible(entries[j].creditID, creditID) else { continue }
                used.insert(j)
                result[i].matchedEntry = j
                if banks[i].balance != nil && banks[i].notice.source.profile.feedsAutomatic {
                    result[i].coveredEntry = j
                }
                if let prior = priorMatches[i] {
                    result[prior.index] = result[i]
                    result[i] = prior.fallback
                }
                break
            }
        }
        for i in banks.indices where banks[i].moveUndone { result[i].moveUndone = true }
        return result
    }
}
