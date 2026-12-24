import Foundation
import XCTest
import CashCore

final class DuplicatePromotionTests: XCTestCase {
    private func candidate(
        _ id: String,
        time: Double = 0,
        source: BankSource = .techcombank,
        title: String = "+ VND 250,000",
        subtitle: String = "",
        body: String = "Tài khoản: 19000000001234\nSố dư: VND 1,250,000",
        balance: Int64? = 1_250_000,
        isFlagged: Bool = true
    ) -> DuplicateRule.Candidate<String> {
        DuplicateRule.Candidate(
            id: id,
            notice: BankNotice(
                source: source,
                title: title,
                subtitle: subtitle,
                body: body,
                receivedAt: Date(timeIntervalSince1970: time)
            ),
            balance: balance,
            isFlagged: isFlagged
        )
    }

    func testPromotesFlaggedSurvivorInPair() {
        let deleted = candidate("a", time: 0, isFlagged: false)
        let survivor = candidate("b", time: 5, isFlagged: true)

        XCTAssertEqual(DuplicateRule.promoted(afterDeleting: deleted, among: [survivor]), "b")
    }

    func testPromotesEarliestByReceivedAtEvenWhenUnsorted() {
        let deleted = candidate("a", time: 0, isFlagged: false)
        let remaining = [
            candidate("late", time: 30),
            candidate("earliest", time: 10),
            candidate("middle", time: 20),
        ]

        XCTAssertEqual(DuplicateRule.promoted(afterDeleting: deleted, among: remaining), "earliest")
    }

    func testEqualTimesPromotesFirstInInputOrder() {
        let deleted = candidate("a", time: 0, isFlagged: false)
        let remaining = [
            candidate("first", time: 10),
            candidate("second", time: 10),
        ]

        XCTAssertEqual(DuplicateRule.promoted(afterDeleting: deleted, among: remaining), "first")
    }

    func testReturnsNilWhenDeletedIsFlaggedOrHasNoBalanceOrNoSurvivors() {
        let survivor = candidate("b", time: 5, isFlagged: true)

        XCTAssertNil(DuplicateRule.promoted(afterDeleting: candidate("a", isFlagged: true), among: [survivor]))
        XCTAssertNil(DuplicateRule.promoted(afterDeleting: candidate("a", balance: nil, isFlagged: false), among: [survivor]))
        XCTAssertNil(DuplicateRule.promoted(afterDeleting: candidate("a", isFlagged: false), among: []))
    }

    func testReturnsNilWhenUnflaggedMatchRemains() {
        let deleted = candidate("a", time: 0, isFlagged: false)
        let flagged = candidate("b", time: 5, isFlagged: true)
        let unflagged = candidate("c", time: 10, isFlagged: false)

        XCTAssertNil(DuplicateRule.promoted(afterDeleting: deleted, among: [flagged, unflagged]))
        XCTAssertNil(DuplicateRule.promoted(afterDeleting: deleted, among: [unflagged, flagged]))
        XCTAssertNil(DuplicateRule.promoted(afterDeleting: deleted, among: [unflagged]))
    }

    func testReturnsNilWhenSurvivorsDifferInFieldOrLackBalance() {
        let deleted = candidate("a", time: 0, isFlagged: false)
        let nonMatches = [
            candidate("diff-source", source: .momo),
            candidate("diff-title", title: "+ VND 250,001"),
            candidate("diff-subtitle", subtitle: "Khác"),
            candidate("diff-body", body: "Tài khoản: 19000000001234\nSố dư: VND 1,250,001"),
            candidate("nil-balance", balance: nil),
        ]

        for survivor in nonMatches {
            XCTAssertNil(DuplicateRule.promoted(afterDeleting: deleted, among: [survivor]), survivor.id)
        }
    }

    func testWindowBoundariesTenMinutesExactVsOneSecondPast() {
        let deleted = candidate("a", time: 0, isFlagged: false)

        for time in [-600.0, 600.0] {
            let survivor = candidate("b", time: time, isFlagged: true)
            XCTAssertEqual(DuplicateRule.promoted(afterDeleting: deleted, among: [survivor]), "b", "time=\(time)")
        }
        for time in [-601.0, 601.0] {
            let survivor = candidate("b", time: time, isFlagged: true)
            XCTAssertNil(DuplicateRule.promoted(afterDeleting: deleted, among: [survivor]), "time=\(time)")
        }
    }

    func testIgnoresDeletedItemWhenStillInRemaining() {
        let deleted = candidate("a", time: 0, isFlagged: false)
        let survivor = candidate("b", time: 5, isFlagged: true)

        XCTAssertEqual(DuplicateRule.promoted(afterDeleting: deleted, among: [deleted, survivor]), "b")
        XCTAssertEqual(DuplicateRule.promoted(afterDeleting: deleted, among: [survivor, deleted]), "b")
        XCTAssertNil(DuplicateRule.promoted(afterDeleting: deleted, among: [deleted]))
    }

    func testUnrelatedUnflaggedNoticesNearbyDoNotBlockPromotion() {
        let deleted = candidate("a", time: 0, isFlagged: false)
        let survivor = candidate("b", time: 5, isFlagged: true)
        let unrelated = [
            candidate("u-source", time: 1, source: .momo, isFlagged: false),
            candidate("u-title", time: 1, title: "- VND 50,000", isFlagged: false),
            candidate("u-subtitle", time: 1, subtitle: "Khác", isFlagged: false),
            candidate("u-body", time: 1, body: "Tài khoản: 19000000001234\nSố dư: VND 999,000", isFlagged: false),
            candidate("u-nil-balance", time: 1, balance: nil, isFlagged: false),
        ]

        XCTAssertEqual(DuplicateRule.promoted(afterDeleting: deleted, among: unrelated + [survivor]), "b")
    }
}
