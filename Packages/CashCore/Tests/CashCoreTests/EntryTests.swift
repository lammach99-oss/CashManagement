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
        let rows = Report.outgoingByCategory(items, from: start, to: end)
        XCTAssertEqual(rows.map(\.categoryID), ["di-lai", "own", nil])
        XCTAssertEqual(rows.map(\.amount), [4, 2, 1])
        XCTAssertEqual(rows.map(\.percent), [57, 29, 14])
        let report = Report.make(items, period: .month, start: start, calendar: calendar)
        XCTAssertEqual(rows.map(\.amount).reduce(0, +), report.outgoing)
        let equal = [item(1, "b"), item(2, "a"), item(3, "c")]
        let tied = Report.outgoingByCategory(equal, from: start, to: end)
        XCTAssertEqual(tied.map(\.categoryID), ["a", "b", "c"])
        XCTAssertEqual(tied.map(\.percent), [34, 33, 33])
        let huge = [item(1, "a", .max), item(2, nil)]
        let capped = Report.outgoingByCategory(huge, from: start, to: end)
        XCTAssertEqual(capped.map(\.amount).reduce(0, +), Int64.max)
        XCTAssertEqual(capped.map(\.percent).reduce(0, +), 100)
        XCTAssertTrue(Report.outgoingByCategory(items, from: end, to: end).isEmpty)
    }

    func testBuiltInCategoriesHaveStableDistinctIDs() {
        let categories = Categories.builtIn
        XCTAssertEqual(categories.filter { $0.direction == .outgoing }.map(\.id),
                       ["an-uong", "di-lai", "mua-sam", "nha-o", "hoa-don", "suc-khoe",
                        "giai-tri", "hoc-tap", "gia-dinh", "dau-tu", "khac-chi"])
        XCTAssertEqual(categories.filter { $0.direction == .incoming }.map(\.id),
                       ["luong", "thuong", "ban-hang", "hoan-tien", "khac-thu"])
    }

    func testManualMatchRequiresSameDirectionAndAmountWithinOneDayEitherWay() {
        let date = Date(timeIntervalSince1970: 100_000)
        func matches(_ seconds: TimeInterval, _ amount: Int64? = 50, _ direction: Direction? = .outgoing) -> Bool {
            DuplicateRule.manualMatch(date: date, amount: 50, direction: .outgoing,
                                      otherDate: date.addingTimeInterval(seconds),
                                      otherAmount: amount, otherDirection: direction)
        }
        XCTAssertTrue(matches(-86_400))
        XCTAssertTrue(matches(86_400))
        XCTAssertFalse(matches(86_401))
        XCTAssertFalse(matches(-86_401))
        XCTAssertFalse(matches(0, 51))
        XCTAssertFalse(matches(0, 50, .incoming))
        XCTAssertFalse(matches(0, nil, nil))
    }

    func testOnlyCorrectionsSinceApplyingTheEntryBlockUndo() {
        let saved = Date(timeIntervalSince1970: 100)
        let earlier = saved.addingTimeInterval(-1)
        let later = saved.addingTimeInterval(1)
        XCTAssertFalse(CardEffect.corrected(since: saved, typedAt: earlier, bankAt: nil))
        XCTAssertFalse(CardEffect.corrected(since: saved, typedAt: nil, bankAt: earlier))
        XCTAssertTrue(CardEffect.corrected(since: saved, typedAt: earlier, bankAt: later))
        XCTAssertTrue(CardEffect.corrected(since: saved, typedAt: later, bankAt: earlier))
    }

    func testEditingSpentIncomeDoesNotCreateCashByClampingTheIntermediateBalance() throws {
        // 100 credited, 80 subsequently spent. Reducing income by 10 leaves 10.
        let edit = try XCTUnwrap(CardEffect(balance: 20, amount: 90, direction: .incoming, replacing: 100))
        XCTAssertEqual(edit.balance, 10)
        XCTAssertEqual(edit.delta, 90)
        XCTAssertFalse(edit.notEnough)
        let short = try XCTUnwrap(CardEffect(balance: 20, amount: 70, direction: .incoming, replacing: 100))
        XCTAssertTrue(short.notEnough)
        XCTAssertEqual(short.balance, 0)
        let debit = try XCTUnwrap(CardEffect(balance: 0, amount: 10, direction: .outgoing, replacing: -30))
        XCTAssertEqual(debit.balance, 20)
        XCTAssertEqual(debit.delta, -10)
    }

    func testCardEffectRecordsOnlyWhatWasDebitedAndRespectsCorrections() throws {
        let payment = try XCTUnwrap(CardEffect(balance: 30, amount: 50, direction: .outgoing))
        XCTAssertTrue(payment.notEnough)
        XCTAssertEqual(payment.balance, 0)
        XCTAssertEqual(payment.delta, -30)
        XCTAssertEqual(CardEffect.undo(payment.delta, balance: 5, corrected: false), 35)
        XCTAssertNil(CardEffect.undo(payment.delta, balance: 5, corrected: true))
        let credit = try XCTUnwrap(CardEffect(balance: 30, amount: 50, direction: .incoming))
        XCTAssertFalse(credit.notEnough)
        XCTAssertEqual(credit.balance, 80)
        XCTAssertEqual(CardEffect.undo(credit.delta, balance: 80, corrected: false), 30)
        let exact = try XCTUnwrap(CardEffect(balance: 30, amount: 30, direction: .outgoing))
        XCTAssertFalse(exact.notEnough)
        XCTAssertEqual(exact.balance, 0)
        XCTAssertNil(CardEffect(balance: .max, amount: 1, direction: .incoming))
        XCTAssertNil(CardEffect(balance: 0, amount: 0, direction: .outgoing))
        XCTAssertNil(CardEffect(balance: 0, amount: -1, direction: .outgoing))
    }
}
