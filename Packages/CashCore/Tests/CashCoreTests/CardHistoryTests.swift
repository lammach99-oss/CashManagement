import CashCore
import Foundation
import XCTest

final class CardHistoryTests: XCTestCase {
    func testWalletAndBankMembership() {
        func includes(_ wallet: Int?, _ source: BankSource?, automatic: Bool = true,
                      credit: CreditKind? = nil, transfer: Transfer? = nil) -> Bool {
            CardHistoryRules.includes(card: 1, automatic: automatic, wallet: wallet,
                                      source: source, credit: credit, transfer: transfer)
        }

        XCTAssertTrue(includes(1, nil, automatic: false))
        XCTAssertFalse(includes(2, nil))
        XCTAssertFalse(includes(nil, nil))
        XCTAssertFalse(includes(nil, .techcombank, automatic: false))
        XCTAssertFalse(includes(nil, .momo))
        XCTAssertTrue(includes(nil, .techcombank))
        XCTAssertTrue(includes(1, .techcombank))
        XCTAssertTrue(includes(2, .techcombank))
        XCTAssertTrue(includes(1, .momo, automatic: false))

        // A completed notice retains its bank source even when edited into a credit purchase.
        XCTAssertFalse(includes(nil, .techcombank, credit: .card))
        XCTAssertTrue(includes(nil, .techcombank, credit: .card, transfer: .payDebt))
        XCTAssertTrue(includes(1, nil, credit: .card, transfer: .payDebt))
        XCTAssertTrue(includes(1, nil, credit: .loan, transfer: .borrow))
        XCTAssertTrue(includes(1, nil, credit: .lent, transfer: .lend))
        XCTAssertTrue(includes(1, nil, credit: .lent, transfer: .collect))
    }

    func testMonthIncludesRowsBeyondPageAndExcludesTransfersRepeatsAndReviews() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 7 * 3600)!
        let start = Date(timeIntervalSince1970: -7 * 3600)
        func row(_ id: Int, _ amount: Int64, _ direction: Direction = .outgoing,
                 review: Bool = false, repeatRow: Bool = false, transfer: Transfer? = nil) -> LedgerItem<Int> {
            LedgerItem(id: id, date: start.addingTimeInterval(Double(id)), direction: direction,
                       amount: amount, needsReview: review, possibleDuplicate: repeatRow, transfer: transfer)
        }
        let rows = [
            row(-1, 900), row(0, 120, .incoming), row(1, 50), row(2, 70, transfer: .payDebt),
            row(3, 50, repeatRow: true), row(4, 200, review: true)
        ]
        let page = CardHistoryRules.page(rows, limit: 2, now: start, calendar: calendar) { $0 }
        XCTAssertEqual(page.entries.map(\.id), [4, 3])
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.month.incoming, 120)
        XCTAssertEqual(page.month.outgoing, 50)
        XCTAssertEqual(page.month.reviewCount, 1)
        XCTAssertEqual(page.month.duplicateCount, 1)

        let nextMonth = row(31 * 86_400, 800)
        let later = CardHistoryRules.page(rows + [nextMonth], limit: 1, now: start, calendar: calendar) { $0 }
        XCTAssertEqual(later.entries.first?.id, nextMonth.id)
        XCTAssertEqual(later.month, page.month)
    }

    func testTiesKeepTheSamePrefixAsLimitGrows() {
        let now = Date(timeIntervalSince1970: 0)
        func page(_ ids: [Int], limit: Int) -> (entries: [Int], hasMore: Bool, month: PeriodTotals) {
            CardHistoryRules.page(ids, limit: limit, now: now, calendar: Calendar(identifier: .gregorian)) {
                LedgerItem(id: $0, date: now, direction: .incoming, amount: 10,
                           needsReview: false, possibleDuplicate: false)
            }
        }
        let first = page([3, 1, 2], limit: 2)
        XCTAssertEqual(first.entries, [1, 2])
        XCTAssertTrue(first.hasMore)
        let all = page([2, 3, 1], limit: 3)
        XCTAssertEqual(all.entries, [1, 2, 3])
        XCTAssertFalse(all.hasMore)
        XCTAssertEqual(first.month, all.month)
        XCTAssertTrue(page([1], limit: 0).hasMore)
        XCTAssertTrue(page([1], limit: -1).entries.isEmpty)
        XCTAssertFalse(page([], limit: 0).hasMore)
    }
}
