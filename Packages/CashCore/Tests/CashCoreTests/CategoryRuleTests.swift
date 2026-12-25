import CashCore
import Foundation
import XCTest

final class CategoryRuleTests: XCTestCase {
    func testSuggestionFoldsAccentsAndDropsTransferTextCodesAndSharedWords() {
        let memo = "Chuyển tiền CK thanh toán GD FT nội dung đến từ VND qua tại cho X a9b 77 Mây, ĐỒ-đỏ đỏ phở"
        let rows: [CategoryRule.Row] = [
            .init(memo: "MAY bánh", direction: .outgoing, categoryID: "food"),
            .init(memo: "đồ", direction: .outgoing, categoryID: "shop"),
            .init(memo: "đỏ", direction: .outgoing, categoryID: nil)
        ]
        XCTAssertEqual(CategoryRule.suggest(memo: memo, categoryID: "shop", earlier: rows), ["DO", "PHO"])
        XCTAssertNil(CategoryRule.suggest(memo: "Mây ck 8z Q", categoryID: "shop", earlier: rows))
    }

    func testReferenceOnlyDebitsCannotShareAFoodRule() {
        let words = CategoryRule.suggest(memo: "GD REF-8391", categoryID: "food", earlier: [])
        XCTAssertNil(words)
        let rules = words.map { [CategoryRule(id: "a", words: $0, source: "cloud",
                                              direction: .outgoing, categoryID: "food")] } ?? []
        let next = category("GD REF-7722", rules)
        let items = [("a", 50, "food" as String?), ("b", 300, next)].map { id, amount, category in
            LedgerItem(id: id, date: Date(timeIntervalSince1970: 1), direction: .outgoing, amount: Int64(amount),
                       needsReview: false, possibleDuplicate: false, categoryID: category)
        }
        let report = PeriodFigures(items, period: .month, start: Date(timeIntervalSince1970: 0),
                                   calendar: Calendar(identifier: .gregorian))
        XCTAssertEqual(report.budget(limit: 100, categoryID: "food")?.spent, 50)
        for memo in ["Mã GD: 8391", "Số FT-8391", "MA AB8391", "Số 8391", "ID: 8391", "TXN-8391"] {
            XCTAssertNil(CategoryRule.suggest(memo: memo, categoryID: "food", earlier: []), memo)
        }
        XCTAssertEqual(CategoryRule.suggest(memo: "Mây REF-8391", categoryID: "food", earlier: []), ["MAY"])
    }

    private let broad = CategoryRule(id: "a", words: ["trà"], source: "cloud", direction: .outgoing, categoryID: "food")
    private let specific = CategoryRule(id: "b", words: ["TRA", "đá"], source: "cloud", direction: .outgoing, categoryID: "drink")

    private func category(_ memo: String, _ rules: [CategoryRule], source: String = "cloud",
                          direction: Direction = .outgoing) -> String? {
        CategoryRule.categoryID(memo: memo, source: source, direction: direction, rules: rules)
    }

    func testWholeWordsInAnyOrderAndMostSpecificMatchWithinSourceAndDirection() {
        XCTAssertEqual(category("Đá / trà sữa", [specific, broad]), "drink")
        XCTAssertEqual(category("trà sữa", [specific, broad]), "food")
        XCTAssertNil(category("trang đá", [specific, broad]))
        XCTAssertNil(category("trà đá", [specific], source: "rain"))
        XCTAssertNil(category("trà đá", [specific], direction: .incoming))
        XCTAssertNil(category("trà", [.init(id: "e", words: [], source: "cloud", direction: .outgoing, categoryID: "x")]))
    }

    func testOnlyDisagreementAmongBestMatchesBlocksChoice() {
        let other = CategoryRule(id: "c", words: ["đá", "xay"], source: "cloud", direction: .outgoing, categoryID: "food")
        let same = CategoryRule(id: "d", words: ["trà", "xay"], source: "cloud", direction: .outgoing, categoryID: "drink")
        XCTAssertNil(category("trà đá xay", [specific, broad, other, same]))
        XCTAssertEqual(category("trà đá xay", [same, broad, specific]), "drink")
    }

    func testReplacementUsesWordSetAndRespectsSourceAndDirection() {
        let other = CategoryRule(id: "c", words: ["da", "tra"], source: "rain", direction: .outgoing, categoryID: "x")
        let income = CategoryRule(id: "d", words: ["da", "tra"], source: "cloud", direction: .incoming, categoryID: "x")
        let new = CategoryRule(id: "e", words: ["ĐÁ", "TRÀ", "trà"], source: "cloud", direction: .outgoing, categoryID: "y")
        let rules = new.replacing(in: [broad, specific, other, income])
        XCTAssertEqual(rules, [broad, other, income, new])
        XCTAssertEqual(category("trà đá", rules), "y")
    }

    func testBackfillOnlyUncategorisedMatchesWithoutOverridingStrongerRules() {
        let rows: [CategoryRule.Row] = [
            .init(memo: "trà", direction: .outgoing, categoryID: "gift"),
            .init(memo: "trà", direction: .incoming, categoryID: nil),
            .init(memo: "trà nóng", direction: .outgoing, categoryID: nil),
            .init(memo: "đá", direction: .outgoing, categoryID: nil),
            .init(memo: "trà đá", direction: .outgoing, categoryID: nil),
            .init(memo: "TRA", direction: .outgoing, categoryID: nil)
        ]
        XCTAssertEqual(broad.backfillIndices(in: rows, rules: [specific]), [2, 5])
    }
}
