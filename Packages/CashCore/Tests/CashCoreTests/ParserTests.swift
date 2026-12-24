import Foundation
import XCTest
import CashCore

final class ParserTests: XCTestCase {
    private let memo = "123456789012-0900000000-NGUYEN VAN A chuyen tien qua MoMo"

    private func parse(_ title: String, _ body: String = "", source: BankSource = .techcombank,
                       subtitle: String = "") -> ParseResult {
        BankParser.parse(BankNotice(source: source, title: title, subtitle: subtitle,
                                    body: body, receivedAt: Date(timeIntervalSince1970: 0)))
    }

    func testObservedIncomingShape() {
        let body = "Tài khoản: 19000000000000\nSố dư: VND 1,234,567\n" + memo
        guard case let .parsed(tx) = parse("+ VND 5,000", body) else { return XCTFail() }
        XCTAssertEqual(tx.direction, .incoming)
        XCTAssertEqual(tx.amount, 5_000)
        XCTAssertEqual(tx.balance, 1_234_567)
        XCTAssertEqual(tx.accountLast4, "0000")
        XCTAssertEqual(tx.description, memo)
    }

    func testOutgoingAssumptionAndUnicodeWhitespace() {
        // The minus title is assumed. We have only observed an incoming notification.
        for sign in ["-", "\u{2212}"] {
            let title = "\t" + sign + "\u{a0}VND\u{a0}9,000 "
            let body = "Tài\tkhoản : 12345678\r\nSố\u{a0}dư:\tVND 0\r\nNội dung"
                .decomposedStringWithCanonicalMapping
            guard case let .parsed(tx) = parse(title, body) else { return XCTFail() }
            XCTAssertEqual(tx.direction, .outgoing)
            XCTAssertEqual(tx.amount, 9_000)
            XCTAssertEqual(tx.balance, 0)
            XCTAssertEqual(tx.accountLast4, "5678")
            XCTAssertEqual(tx.description, "Nội dung")
        }
    }

    func testOnlyTitleCanSupplyDirectionAndAmount() {
        for title in ["", "VND 5,000", "Mã OTP", "Khuyến mãi", "Hoàn + VND 5,000",
                      "+ VND 5,000 ưu đãi", "+ USD 5", "+ VND -5", "+ VND 0", "+ VND 0,000",
                      "+ VND 5,00", "+ VND ,500", "+ VND 1,,000", "+ VND 1234,000", "+ VND 100,",
                      "+ VND ٥", "+ VND 1.20", "+ VND 2 000", "+ VND 9,223,372,036,854,775,808",
                      "\0👩🏽‍💻", "+ VND " + String(repeating: "9", count: 8_192)] {
            guard case .needsReview(.invalidTitle) = parse(title, "- VND 500", subtitle: "+ VND 20")
            else { return XCTFail("Expected review for an invalid title") }
        }
    }

    func testBalanceIsOptionalAndRequiresOneValidLabelledLine() {
        for body in ["", "VND 500", "Ghi chú: Số dư: VND 500", "Số dư: 500",
                     "Số dư: VND 5,00", "Số dư: VND 9223372036854775808",
                     "Số dư: VND 1,000 còn lại", "Số dư: VND 5\nSố dư: VND 6"] {
            guard case let .parsed(tx) = parse("+ VND 9223372036854775807", body, subtitle: "Số dư: VND 1")
            else { return XCTFail() }
            XCTAssertEqual(tx.amount, Int64.max)
            XCTAssertNil(tx.balance)
            XCTAssertNil(tx.accountLast4)
        }
    }

    func testMalformedAccountDoesNotLeakIntoDescription() {
        guard case let .parsed(tx) = parse("+VND1", "Tài khoản: 123X5678\nNội dung")
        else { return XCTFail() }
        XCTAssertNil(tx.accountLast4)
        XCTAssertEqual(tx.description, "Nội dung")
    }

    func testAccountLabelsAndSeparatorsPreserveMemoCodes() {
        for label in ["Tài khoản", "TÀI\tKHOẢN".decomposedStringWithCanonicalMapping, "TK", "tk"] {
            for separator in [":", " ： ", "\u{a0}"] {
                let body = "  \(label)\(separator)0012345678\n\(memo)"
                guard case let .parsed(tx) = parse("+VND1", body) else { return XCTFail() }
                XCTAssertEqual(tx.accountLast4, "5678", label + separator)
                XCTAssertEqual(tx.description, memo)
            }
        }
    }

    func testAccountLinesAreDroppedEvenWithoutCleanDigits() {
        for line in ["TK", "tk 123", "TK：1234 5678", "Tài khoản 1234x5678",
                     "TÀI KHOẢN: 12345678 (VND)", "TK: ١٢٣٤", "TK-12345678"] {
            guard case let .parsed(tx) = parse("+VND1", "Đầu\n\(line)\n\(memo)") else { return XCTFail() }
            XCTAssertNil(tx.accountLast4, line)
            XCTAssertEqual(tx.description, "Đầu\n" + memo, line)
        }
    }

    func testAccountLabelMustBeAWholeWordAtLineStart() {
        let text = "TK12345678\nTK_REF: 99887766\nTài khoảnABC\nChuyển TK: 12345678\n" + memo
        guard case let .parsed(tx) = parse("+VND1", "TK 0123\n" + text) else { return XCTFail() }
        XCTAssertEqual(tx.accountLast4, "0123")
        XCTAssertEqual(tx.description, text)
    }

    func testUngroupedLeadingZerosAreRejected() {
        for number in ["00", "0500"] {
            guard case .needsReview(.invalidTitle) = parse("+ VND " + number) else { return XCTFail(number) }
            guard case let .parsed(tx) = parse("+VND1", "Số dư: VND " + number) else { return XCTFail() }
            XCTAssertNil(tx.balance, number)
        }
    }

    func testMoMoAlwaysNeedsReviewEvenWithBankShapedText() {
        for title in ["", "+ VND 5,000", "- VND 25"] {
            guard case .needsReview(.noTemplate) = parse(title, "Số dư: VND 20", source: .momo)
            else { return XCTFail() }
        }
    }
}
