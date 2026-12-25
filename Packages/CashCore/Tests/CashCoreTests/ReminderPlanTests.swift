import CashCore
import Foundation
import XCTest

final class ReminderPlanTests: XCTestCase {
    private func alert(_ key: String, subject: String = "a", at seconds: Double? = nil,
                       title: String = "Nhắc", body: String = "Hôm nay", actionSet: String? = nil) -> ReminderAlert {
        ReminderAlert(key: key, subject: subject, fireDate: seconds.map { Date(timeIntervalSince1970: $0) },
                      title: title, body: body, route: .credit(subject), actionSet: actionSet)
    }

    func testEachSubjectGetsItsNextAlertThenNearestWins() {
        let first = alert("1", at: 1)
        let second = alert("2", at: 2)
        let other = alert("3", subject: "b", at: 20)
        let wanted = [alert("4", at: 3), other, second, first]
        let plan = ReminderPlan(wanted: wanted, pending: [], capacity: 3)
        XCTAssertEqual(plan.add, [first, other, second])
        XCTAssertEqual(ReminderPlan(wanted: Array(wanted.reversed()), pending: [], capacity: 2).add, [first, other])
    }

    func testNowPrecedesDatesAndTiesUseStableKey() {
        let a = alert("a")
        let b = alert("b", subject: "b")
        let dated = alert("0", subject: "c", at: 1)
        let plan = ReminderPlan(wanted: [dated, b, a], pending: [.init(identifier: a.identifier, alert: a)], capacity: 2)
        XCTAssertEqual(plan.keep, [a])
        XCTAssertEqual(plan.add, [b])
        XCTAssertTrue(plan.remove.isEmpty)
    }

    func testChangedTextDateOrActionSetReplacesSameKey() {
        let old = alert("a", at: 1)
        for updated in [alert("a", at: 1, title: "Mới"), alert("a", at: 1, body: "Ngày mai"),
                        alert("a", at: 2), alert("a"), alert("a", at: 1, actionSet: "actions")] {
            let plan = ReminderPlan(wanted: [updated], pending: [.init(identifier: old.identifier, alert: old)], capacity: 1)
            XCTAssertEqual(plan.add, [updated])
            XCTAssertEqual(plan.remove, [old.identifier])
            XCTAssertTrue(plan.keep.isEmpty)
        }
    }

    func testReinstallReplacesSignatureWhileKeepingCreditAndIgnoringForeignRequests() throws {
        let credit = alert("credit", at: 10)
        func signature(_ seconds: Double) -> ReminderAlert {
            ReminderAlert(key: "signature.24", subject: "signature", fireDate: Date(timeIntervalSince1970: seconds),
                          title: "Reminder", body: "Signature", route: .signature)
        }
        let previous = signature(20)
        let updated = signature(30)
        let plan = ReminderPlan(wanted: [credit, updated], pending: [
            .init(identifier: credit.identifier, alert: credit),
            .init(identifier: previous.identifier, alert: previous),
            .init(identifier: "other", alert: nil)
        ], capacity: 2)
        XCTAssertEqual(plan.keep, [credit])
        XCTAssertEqual(plan.add, [updated])
        XCTAssertEqual(plan.remove, [previous.identifier])
        for route in [credit.route, updated.route, .recurring("a", day: 20260105), .report(month: 20260101), .budgets] {
            let payload = try JSONEncoder().encode(route)
            XCTAssertEqual(try JSONDecoder().decode(ReminderRoute.self, from: payload), route)
        }
    }

    func testNoRoomRemovesOnlyOwnedAndLegacyRequests() {
        let old = alert("a")
        let legacy = "CashManagement.credit.old.1"
        let plan = ReminderPlan(wanted: [old], pending: [
            .init(identifier: legacy, alert: nil),
            .init(identifier: "CashManagement.other", alert: nil),
            .init(identifier: old.identifier, alert: old)
        ], capacity: 0)
        XCTAssertEqual(plan.remove, [legacy, old.identifier])
        XCTAssertTrue(plan.add.isEmpty)
    }

    func testImmediateWarningsLeaveSixtyScheduledSubjectsIntact() {
        let scheduled = (0..<61).map { alert(String($0), subject: String($0), at: Double($0 + 1)) }
        let pending = scheduled.prefix(60).map { ReminderPlan.Pending(identifier: $0.identifier, alert: $0) }
        let warning = alert("warning", subject: "budget")
        let plan = ReminderPlan(wanted: scheduled + [warning, warning], pending: pending, capacity: 64)
        XCTAssertEqual(plan.keep, Array(scheduled.prefix(60)))
        XCTAssertEqual(plan.add, [warning])
        XCTAssertTrue(plan.remove.isEmpty)
    }

    func testAtMostSixtyDistinctAlerts() {
        let wanted = (0..<65).map { alert(String($0), at: Double($0)) }
        let plan = ReminderPlan(wanted: [wanted[0]] + wanted, pending: [], capacity: 64)
        XCTAssertEqual(plan.add, Array(wanted.prefix(60)))
    }
}
