import Foundation
import XCTest
import CashCore

final class DuplicateTests: XCTestCase {
    private func notice(_ time: Double = 0, source: BankSource = .techcombank,
                        title: String = "+ VND 1", subtitle: String = "", body: String = "Số dư: VND 2") -> BankNotice {
        BankNotice(source: source, title: title, subtitle: subtitle, body: body,
                   receivedAt: Date(timeIntervalSince1970: time))
    }

    func testWindowIncludesBothEndpointsAndAllowsZeroBalance() {
        for time in [-600.0, -1, 0, 1, 600] {
            XCTAssertTrue(DuplicateRule.matches(notice(time), previous: notice(), parsedBalance: 0))
        }
        for time in [-600.001, 600.001] {
            XCTAssertFalse(DuplicateRule.matches(notice(time), previous: notice(), parsedBalance: 2))
        }
    }

    func testEveryRawFieldMustMatchAndBalanceIsRequired() {
        for different in [notice(source: .momo), notice(title: "+VND 1"),
                          notice(subtitle: "Khác"), notice(body: "Số dư: VND 3")] {
            XCTAssertFalse(DuplicateRule.matches(notice(), previous: different, parsedBalance: 2))
        }
        XCTAssertFalse(DuplicateRule.matches(notice(), previous: notice(), parsedBalance: nil))
    }
}
