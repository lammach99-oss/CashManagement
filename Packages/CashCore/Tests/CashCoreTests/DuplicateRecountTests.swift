import CashCore
import Foundation
import XCTest

final class DuplicateRecountTests: XCTestCase {
    private func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    private func bank(_ seconds: Double, body: String = "Số dư: VND 900", balance: Int64? = 900,
                      group: String? = nil, arrivedAt: Date? = nil, countedByUser: Bool = false,
                      creditID: String? = nil) -> DuplicateRule.Bank {
        let input = BankNotice(source: .techcombank, title: "- VND 123", subtitle: "", body: body,
                               receivedAt: time(seconds))
        return DuplicateRule.Bank(input, balance: balance, group: group, arrivedAt: arrivedAt,
                                  countedByUser: countedByUser, creditID: creditID)
    }

    func testBankBalanceCoversOnlyPairedManualPostingInEitherOrder() {
        for entered in [time(90), time(110)] {
            for delta in [Int64(-100_000), 100_000] {
                let rows = [bank(100, balance: 900_000)]
                let dates = [time(200), entered]
                let match = DuplicateRule.recount(rows, manual: dates)[0]
                XCTAssertEqual(match.coveredEntry, 1)
                let anchor = Portfolio.bankBalance([BalanceReading(account: nil, balance: 900_000, date: time(100))])
                let posting = WalletBalance.postingDate(entered, coveredAt: match.coveredEntry == 1 ? match.receivedAt : nil)
                let wallet = WalletBalance(bank: anchor, entries: [(posting, delta)])
                XCTAssertEqual(wallet.amount, 900_000)
                XCTAssertNil(DuplicateRule.recount(rows, manual: dates, deleting: 0)[0].coveredEntry)
                XCTAssertNil(DuplicateRule.recount(rows, manual: [time(99_000)])[0].coveredEntry)
                XCTAssertNil(DuplicateRule.recount([bank(100, countedByUser: true)], manual: dates)[0].coveredEntry)
                XCTAssertNil(DuplicateRule.recount([bank(100, balance: nil)], manual: dates)[0].coveredEntry)
            }
        }
    }

    func testPairedDebitUsesFullFallbackEvenWhenBankHasLittleLeft() throws {
        let anchor = Portfolio.bankBalance([BalanceReading(account: nil, balance: 10, date: time(2))])
        let wallet = WalletBalance(bank: anchor, entries: [])
        let posting = try XCTUnwrap(wallet.posting(100, .outgoing, at: time(3), coveredAt: time(2)))
        XCTAssertEqual(posting.preview, .remaining(10))
        XCTAssertEqual(posting.delta, -100)
        XCTAssertEqual(WalletBalance(typed: 110, updatedAt: time(1), entries: [(time(3), posting.delta)]).amount, 10)
    }

    func testCardPurchasesNeverPairButRepaymentsCan() {
        XCTAssertFalse(DuplicateRule.canMatch(credit: .card, transfer: nil))
        XCTAssertTrue(DuplicateRule.canMatch(credit: .card, transfer: .payDebt))
        XCTAssertTrue(DuplicateRule.canMatch(credit: .loan, transfer: nil))
    }

    func testSameAmountRequiresCompatibleCreditsEvenWithoutABalance() {
        let loan = DuplicateRule.Manual(time(0), creditID: "loan")
        let card = bank(1, balance: nil, creditID: "card")
        XCTAssertFalse(DuplicateRule.recount([card], entries: [loan])[0].matchesEntry)
        let unlinked = DuplicateRule.Manual(time(0))
        let match = DuplicateRule.recount([card], entries: [unlinked])[0]
        XCTAssertEqual(match.matchedEntry, 0)
        XCTAssertNil(match.coveredEntry)
        XCTAssertEqual(DuplicateRule.recount([bank(1)], entries: [loan])[0].matchedEntry, 0)
    }

    func testBlockedFirstPairLeavesBothSidesAvailable() {
        let a = DuplicateRule.Manual(time(0), creditID: "a")
        let b = DuplicateRule.Manual(time(1), creditID: "b")
        let first = bank(2, creditID: "b")
        let last = bank(3, body: "Other", creditID: "a")
        XCTAssertEqual(DuplicateRule.recount([first], entries: [a, b])[0].coveredEntry, 1)
        XCTAssertEqual(DuplicateRule.recount([first, last], entries: [a]).map(\.matchesEntry), [false, true])
        XCTAssertEqual(DuplicateRule.recount([last, first], entries: [b, a]).map(\.coveredEntry), [1, 0])
    }

    func testPromotedRepeatUsesInheritedCreditBeforeMatching() {
        let rows = [bank(0, creditID: "a"), bank(1)]
        let entry = DuplicateRule.Manual(time(2), creditID: "b")
        XCTAssertFalse(DuplicateRule.recount(rows, entries: [entry], deleting: 0)[1].matchesEntry)
    }

    func testOnlyPromotedRepeatWithoutItsOwnLinkInherits() {
        let rows = [bank(0), bank(60), bank(100), bank(110, body: "Other")]
        let result = DuplicateRule.recount(rows, manual: [], deleting: 0)
        XCTAssertEqual(result.map { $0.inheritsLink(hasOwn: false) }, [false, true, false, false])
        XCTAssertFalse(result[1].inheritsLink(hasOwn: true))
        XCTAssertFalse(DuplicateRule.recount(rows, manual: [], deleting: 1)[0].inheritsLink(hasOwn: false))
    }

    func testLegacyFlagBridgesDeletedMiddleOnlyForIdenticalContent() {
        let late = DuplicateRule.Bank(BankNotice(source: .techcombank, title: "- VND 123", subtitle: "",
            body: "Số dư: VND 900", receivedAt: time(1080)), balance: 900, group: nil, legacyRepeat: true)
        let result = DuplicateRule.recount([late, bank(0), bank(900, body: "Other"), bank(1800)], manual: [])
        XCTAssertEqual(result.map(\.possibleDuplicate), [true, false, false, false])
        XCTAssertEqual(result[0].group, result[1].group)
    }

    func testFourPaymentsRecountAfterDateAndAmountEdits() {
        let x = bank(3600)
        let y = bank(87300)
        let a = time(0), b = time(1800), edited = time(91800)
        func matched(_ manual: [Date]) -> [Bool] {
            DuplicateRule.recount([y, x], manual: manual).map(\.matchesEntry)
        }
        XCTAssertEqual(matched([b, a]), [true, true])
        XCTAssertEqual(matched([edited, b]), [true, true])
        XCTAssertEqual(matched([a]), [false, true])
        XCTAssertEqual(matched([b]), [false, true])
        XCTAssertEqual(matched([edited]), [true, false])
        XCTAssertEqual(matched([]), [false, false])
    }

    func testInclusiveWindowAndUnmatchedRowsOnBothSides() {
        let banks = [bank(0), bank(200_000), bank(400_000)]
        let dates = [-86_401, -86_400, 113_599, 486_400].map { time(Double($0)) }
        XCTAssertEqual(DuplicateRule.recount(banks, manual: dates).map(\.matchesEntry), [true, false, true])
        XCTAssertFalse(DuplicateRule.recount([bank(0)], manual: [time(86_401)])[0].matchesEntry)
    }

    func testOverlappingRepeatsSurviveEveryDeletionOrder() {
        for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            var ids = [0, 1, 2]
            var rows = [bank(0), bank(540), bank(1080)]
            for id in order {
                let result = DuplicateRule.recount(rows, manual: [time(-86_400)])
                XCTAssertEqual(Set(result.map(\.group)).count, 1)
                XCTAssertEqual(result.filter(\.matchesEntry).count, 1)
                XCTAssertTrue(result.allSatisfy(\.possibleDuplicate))
                rows = result.map { bank($0.receivedAt.timeIntervalSince1970, group: $0.group) }
                let index = ids.firstIndex(of: id)!
                var remaining = DuplicateRule.recount(rows, manual: [], deleting: index)
                remaining.remove(at: index)
                ids.remove(at: index)
                XCTAssertEqual(remaining.filter { !$0.possibleDuplicate }.count, ids.isEmpty ? 0 : 1)
                if let first = remaining.first { XCTAssertEqual(first.receivedAt, time(0)) }
                rows = remaining.map { bank($0.receivedAt.timeIntervalSince1970, group: $0.group) }
            }
        }
    }

    func testAllProcessingOrdersWithInterleavedOverridesAndDeletions() {
        struct Row {
            let id: Int
            var effective: Double
            var history: Set<Int>
            var group: String?
            var counted = false
        }
        func arrival(_ id: Int) -> Double { Double(id) * 540 }

        func check(_ rows: [Row], pending: Set<Int>, deleting: Int? = nil) {
            let inputs = rows.map {
                bank($0.effective, group: $0.group, arrivedAt: time(arrival($0.id)), countedByUser: $0.counted)
            }
            let free = DuplicateRule.recount(inputs, manual: [], deleting: deleting)
            let matched = DuplicateRule.recount(inputs, manual: [time(-86_400)], deleting: deleting)
            var live = [Row]()
            for i in rows.indices where i != deleting {
                var row = rows[i]
                let peers = rows.indices.filter { $0 != deleting && row.history.contains(rows[$0].id) }
                let first = peers.filter { !rows[$0].counted }.map { rows[$0].id }.min()
                let original = first == row.id
                let earliest = arrival(row.history.min()!)
                let firstSurvivor = peers.map { rows[$0].id }.min() == row.id
                let effective = original || firstSurvivor ? earliest : arrival(row.id)
                XCTAssertEqual(free[i].receivedAt, time(effective))
                XCTAssertEqual(matched[i].receivedAt, time(effective))
                XCTAssertEqual(free[i].possibleDuplicate, !original && !row.counted)
                XCTAssertEqual(matched[i].matchesEntry, original && earliest == 0)
                XCTAssertEqual(matched[i].possibleDuplicate, !row.counted && (!original || earliest == 0))
                for j in rows.indices where j != deleting {
                    XCTAssertEqual(free[i].group == free[j].group, peers.contains(j))
                }
                row.group = free[i].group
                row.effective = free[i].receivedAt.timeIntervalSince1970
                live.append(row)
            }

            // Brute force: inspect every live neighbour. Keep deleted IDs in the history
            // of surviving members, but never use a deleted neighbour to join a new row.
            for id in pending {
                var next = live
                var history: Set<Int> = [id]
                for row in live where abs(row.id - id) == 1 { history.formUnion(row.history) }
                for i in live.indices where history.contains(live[i].id) { next[i].history = history }
                next.append(Row(id: id, effective: arrival(id), history: history))
                check(next, pending: pending.subtracting([id]))
            }
            for i in live.indices {
                check(live, pending: pending, deleting: i)
                if !live[i].counted {
                    var next = live
                    next[i].counted = true
                    check(next, pending: pending)
                }
            }
        }
        check([], pending: [0, 1, 2])
    }

    func testLateBridgeJoinsStoredGroupsAndTransfersAnInheritedTime() {
        let rows = [bank(1080, group: "late"), bank(0, group: "early", arrivedAt: time(540)),
                    bank(1620, group: "late"), bank(2160, group: "other")]
        let result = DuplicateRule.recount(rows, manual: [time(-86_400)], deleting: 1)
        XCTAssertEqual(Set(result.map(\.group)).count, 1)
        XCTAssertEqual(result[0].receivedAt, time(0))
        XCTAssertTrue(result[0].matchesEntry)
        XCTAssertTrue(result[2].possibleDuplicate)
        XCTAssertTrue(result[3].possibleDuplicate)
    }

    func testSuccessorMatchesAtTheOriginalTimeBeforeALaterBankPayment() {
        let rows = [bank(0, group: "same"), bank(100, body: "Other"), bank(540, group: "same")]
        let result = DuplicateRule.recount(rows, manual: [time(0)], deleting: 0)
        XCTAssertEqual(result[2].receivedAt, time(0))
        XCTAssertTrue(result[2].matchesEntry)
        XCTAssertFalse(result[1].possibleDuplicate)
    }

    func testLegacyRowsWithoutGroupsIgnoreStaleFlagsAndInterleavedContent() {
        let rows = [bank(1080), bank(0), bank(300, body: "Different"), bank(540), bank(1681)]
        let result = DuplicateRule.recount(rows, manual: [])
        XCTAssertEqual(result.map(\.possibleDuplicate), [true, false, false, true, false])
        XCTAssertEqual(result[0].group, result[1].group)
        let plain = [bank(0, balance: nil), bank(1, balance: nil)]
        XCTAssertEqual(DuplicateRule.recount(plain, manual: [time(0)]).map(\.possibleDuplicate), [true, false])
    }
}
