import CashCore
import Foundation
import XCTest

final class DuplicateRecountTests: XCTestCase {
    private func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    private func bank(_ seconds: Double, body: String = "Số dư: VND 900", balance: Int64? = 900,
                      group: String? = nil) -> DuplicateRule.Bank {
        let input = BankNotice(source: .techcombank, title: "- VND 123", subtitle: "", body: body,
                               receivedAt: time(seconds))
        return DuplicateRule.Bank(input, balance: balance, group: group)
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
