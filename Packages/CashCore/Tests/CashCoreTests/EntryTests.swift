import CashCore
import Foundation
import XCTest

final class EntryTests: XCTestCase {
    func testSpendingUsesTheSamePeriodAndExclusionsAsReport() {
        let start = Date(timeIntervalSince1970: 0)
        let calendar = Calendar(identifier: .gregorian)
        let end = Report.shift(start, by: 1, period: .month, calendar: calendar)
        func item(_ id: Int, _ category: String?, _ amount: Int64? = 1, date: Date? = nil,
                  direction: Direction = .outgoing, review: Bool = false, duplicate: Bool = false) -> LedgerItem<Int> {
            LedgerItem(id: id, date: date ?? start, direction: direction, amount: amount,
                       needsReview: review, possibleDuplicate: duplicate, categoryID: category)
        }
        let items = [item(1, nil), item(2, "own", 2), item(3, "di-lai", 3), item(4, "di-lai"),
                     item(5, nil, date: end), item(6, nil, date: start.addingTimeInterval(-1)),
                     item(7, nil, direction: .incoming), item(8, nil, review: true),
                     item(9, nil, duplicate: true), item(10, "ignored", nil)]
        func figures(_ rows: [LedgerItem<Int>]) -> PeriodFigures<Int> {
            PeriodFigures(rows, period: .month, start: start, calendar: calendar)
        }
        let report = figures(items)
        let rows = report.categories
        XCTAssertEqual(rows.map(\.categoryID), ["di-lai", "own", nil])
        XCTAssertEqual(rows.map(\.amount), [4, 2, 1])
        XCTAssertEqual(rows.map(\.percent), [57, 29, 14])
        XCTAssertEqual(rows.map(\.amount).reduce(0, +), report.totals.outgoing)
        let equal = [item(1, "b"), item(2, "a"), item(3, "c")]
        let tied = figures(equal).categories
        XCTAssertEqual(tied.map(\.categoryID), ["a", "b", "c"])
        XCTAssertEqual(tied.map(\.percent), [34, 33, 33])
        let huge = [item(1, "a", .max), item(2, nil)]
        let capped = figures(huge).categories
        XCTAssertEqual(capped.map(\.amount).reduce(0, +), Int64.max)
        XCTAssertEqual(capped.map(\.percent).reduce(0, +), 100)
        XCTAssertTrue(figures([item(11, nil, date: end)]).categories.isEmpty)
    }

    func testBuiltInCategoriesHaveStableDistinctIDs() {
        let categories = Categories.builtIn
        XCTAssertEqual(categories.filter { $0.direction == .outgoing }.map(\.id),
                       ["an-uong", "di-lai", "mua-sam", "nha-o", "hoa-don", "suc-khoe",
                        "giai-tri", "hoc-tap", "gia-dinh", "dau-tu", "khac-chi"])
        XCTAssertEqual(categories.filter { $0.direction == .incoming }.map(\.id),
                       ["luong", "thuong", "ban-hang", "hoan-tien", "khac-thu"])
    }

    private func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    func testEditingSpentIncomeAndDeletingInEitherOrder() {
        let credit = (time(1), Int64(100_000))
        let debit = (time(2), Int64(-80_000))
        let spent = WalletBalance(entries: [debit, credit])
        XCTAssertEqual(spent.amount, 20_000)
        XCTAssertEqual(spent.updatedAt, time(2))
        let withoutIncome = WalletBalance(entries: [debit])
        XCTAssertEqual(withoutIncome.amount, 0)
        XCTAssertTrue(withoutIncome.isNegative)
        XCTAssertFalse(WalletBalance(entries: [debit, (time(3), 80_000)]).isNegative)
        XCTAssertEqual(withoutIncome.posting(70_000, .incoming, at: time(1))?.preview, .missing(10_000))
        XCTAssertEqual(WalletBalance(entries: [(time(1), 70_000), debit]).amount, 0)
        XCTAssertEqual(withoutIncome.posting(100_000, .incoming, at: time(1))?.preview, .remaining(20_000))
        XCTAssertEqual(WalletBalance(entries: [credit]).amount, 100_000)
        XCTAssertEqual(WalletBalance(entries: []).amount, 0)
        XCTAssertNil(WalletBalance(entries: []).updatedAt)
        XCTAssertEqual(WalletBalance(entries: [debit, (time(3), 10_000)]).amount, 0)
        XCTAssertEqual(WalletBalance(entries: [(time(3), 10_000)]).amount, 10_000)
    }

    func testBankCorrectionDeletionAndMoveToAnotherCard() throws {
        let bank = Portfolio.bankBalance([BalanceReading(account: nil, balance: 500_000, date: time(3))])
        let debit = (time(2), Int64(-80_000))
        let corrected = WalletBalance(bank: bank, entries: [debit])
        XCTAssertEqual(corrected.amount, 500_000)
        XCTAssertEqual(corrected.updatedAt, time(3))
        let old = try XCTUnwrap(corrected.posting(600_000, .outgoing, at: time(2)))
        XCTAssertEqual(old.delta, -600_000)
        XCTAssertNil(old.preview)
        let later = (time(4), Int64(10_000))
        XCTAssertEqual(WalletBalance(bank: bank, entries: [debit, later]).amount, 510_000)
        XCTAssertEqual(WalletBalance(entries: [debit, later]).amount, 0)
        XCTAssertEqual(WalletBalance(entries: [debit]).amount, 0)
        XCTAssertEqual(WalletBalance(entries: []).amount, 0)

        let destination = WalletBalance(typed: 5, updatedAt: time(2), entries: [])
        let moved = try XCTUnwrap(destination.posting(100_000, .incoming, at: time(3)))
        XCTAssertEqual(moved.preview, .remaining(100_005))
        XCTAssertEqual(WalletBalance(typed: 5, updatedAt: time(2), entries: [(time(3), moved.delta)]).amount, 100_005)
    }

    func testTypedOrFrozenBalanceSupersedesEarlierEntriesAndWinsOverOlderBank() {
        let bank = Portfolio.bankBalance([BalanceReading(account: nil, balance: 500, date: time(2))])
        let entries: [(Date, Int64)] = [(time(1), -50), (time(2), 90), (time(4), -10)]
        let typed = WalletBalance(typed: 300, updatedAt: time(3), bank: bank, entries: entries)
        XCTAssertEqual(typed.amount, 290)
        XCTAssertEqual(typed.updatedAt, time(4))
        XCTAssertEqual(WalletBalance(typed: 300, updatedAt: time(3), entries: [entries[2]]).amount, 290)
        XCTAssertEqual(WalletBalance(typed: 300, updatedAt: time(2), bank: bank, entries: entries).amount, 490)
    }

    func testPartialDebitAndDeletion() throws {
        let before = WalletBalance(typed: 30_000, updatedAt: time(1), entries: [])
        let payment = try XCTUnwrap(before.posting(50_000, .outgoing, at: time(2)))
        XCTAssertEqual(payment.delta, -30_000)
        XCTAssertEqual(payment.preview, .missing(20_000))
        let after = WalletBalance(typed: 30_000, updatedAt: time(1), entries: [(time(2), payment.delta)])
        XCTAssertEqual(after.amount, 0)
        XCTAssertEqual(before.amount, 30_000)
        XCTAssertEqual(before.posting(30_000, .outgoing, at: time(2))?.preview, .remaining(0))
        XCTAssertNil(before.posting(.max, .incoming, at: time(2)))
    }
}
