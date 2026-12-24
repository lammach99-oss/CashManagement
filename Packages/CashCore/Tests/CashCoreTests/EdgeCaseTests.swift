import Foundation
import XCTest
import CashCore

final class EdgeCaseTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeNotice(
        source: BankSource = .techcombank,
        title: String,
        subtitle: String = "",
        body: String = "",
        receivedAt: Date? = nil
    ) -> BankNotice {
        BankNotice(
            source: source,
            title: title,
            subtitle: subtitle,
            body: body,
            receivedAt: receivedAt ?? baseTime
        )
    }

    // MARK: - NFD text

    func testExplicitNFDVietnameseLabelsAndDescription() {
        let body = "Ta\u{0300}i khoa\u{0309}n: 19000000004321\n"
            + "So\u{0302}\u{0301} du\u{031B}: VND 1,234,567\n"
            + "No\u{0323}\u{0302}i dung chuye\u{0302}\u{0309}n tie\u{0302}\u{0300}n"
        let result = BankParser.parse(makeNotice(title: "+ VND 250,000", body: body))
        guard case let .parsed(tx) = result else {
            return XCTFail("Expected NFD Techcombank notice to parse")
        }
        XCTAssertEqual(tx.direction, .incoming)
        XCTAssertEqual(tx.amount, 250_000)
        XCTAssertEqual(tx.balance, 1_234_567)
        XCTAssertEqual(tx.accountLast4, "4321")
        XCTAssertEqual(tx.description, "Nội dung chuyển tiền")
    }

    // MARK: - NBSP

    func testNBSPWhitespaceAroundTokensAndLabels() {
        let title = "\u{00A0}+\u{00A0}VND\u{00A0}12,000\u{00A0}"
        let body = "\u{00A0}Tài\u{00A0}khoản\u{00A0}:\u{00A0}190000008899\u{00A0}\n"
            + "\u{00A0}Số\u{00A0}dư\u{00A0}:\u{00A0}VND\u{00A0}50,000\u{00A0}\n"
            + "\u{00A0}NGUYEN VAN B chuyen tien\u{00A0}"
        let result = BankParser.parse(makeNotice(title: title, body: body))
        guard case let .parsed(tx) = result else {
            return XCTFail("Expected NBSP-delimited notice to parse")
        }
        XCTAssertEqual(tx.direction, .incoming)
        XCTAssertEqual(tx.amount, 12_000)
        XCTAssertEqual(tx.balance, 50_000)
        XCTAssertEqual(tx.accountLast4, "8899")
        XCTAssertEqual(tx.description, "NGUYEN VAN B chuyen tien")
    }

    func testNBSPInsideAmountIsRejected() {
        let result = BankParser.parse(makeNotice(title: "+ VND 5\u{00A0}000", body: "Số dư: VND 10,000"))
        guard case .needsReview(.invalidTitle) = result else {
            return XCTFail("Expected NBSP inside numeric grouping to require review")
        }
    }

    // MARK: - CRLF

    func testCRLFInTitleAndMultilineBody() {
        let title = "\r\n+ VND 45,000\r\n"
        let body = "Tài khoản: 19000000007777\r\n\r\nSố dư: VND 900,000\r\nDong 1\r\n\r\nDong 2\r\n"
        let result = BankParser.parse(makeNotice(title: title, body: body))
        guard case let .parsed(tx) = result else {
            return XCTFail("Expected CRLF notice to parse")
        }
        XCTAssertEqual(tx.direction, .incoming)
        XCTAssertEqual(tx.amount, 45_000)
        XCTAssertEqual(tx.balance, 900_000)
        XCTAssertEqual(tx.accountLast4, "7777")
        XCTAssertEqual(tx.description, "Dong 1\nDong 2")
        XCTAssertFalse(tx.description.unicodeScalars.contains("\r"))
    }

    // MARK: - U+2212 (Unicode minus)

    func testUnicodeMinusOutgoingAndDashRejections() {
        // Outgoing "-" / U+2212 title format is an assumption until a real outgoing Techcombank sample is observed.
        let valid = BankParser.parse(makeNotice(
            title: "\u{2212} VND 125,000",
            body: "Tài khoản: 19000000002468\nSố dư: VND 1,000,000\nThanh toan gia lap"
        ))
        guard case let .parsed(tx) = valid else {
            return XCTFail("Expected U+2212 outgoing title to parse")
        }
        XCTAssertEqual(tx.direction, .outgoing)
        XCTAssertEqual(tx.amount, 125_000)
        XCTAssertEqual(tx.balance, 1_000_000)
        XCTAssertEqual(tx.accountLast4, "2468")
        XCTAssertEqual(tx.description, "Thanh toan gia lap")

        // Zero, overflow, and non-minus dashes (en-dash U+2013, em-dash U+2014) must require review.
        for title in [
            "\u{2212} VND 0",
            "- VND 0",
            "\u{2212} VND 9,223,372,036,854,775,808",
            "- VND 9,223,372,036,854,775,808",
            "\u{2013} VND 5,000",
            "\u{2014} VND 5,000"
        ] {
            let res = BankParser.parse(makeNotice(title: title, body: "Số dư: VND 500"))
            guard case .needsReview(.invalidTitle) = res else {
                XCTFail("Expected needsReview(.invalidTitle) for title: \(title)")
                continue
            }
        }
    }

    // MARK: - Overflow & Int64 boundaries

    func testInt64MaxAndOverflowBoundaries() {
        let maxIncoming = BankParser.parse(makeNotice(
            title: "+ VND 9,223,372,036,854,775,807",
            body: "Số dư: VND 9,223,372,036,854,775,807"
        ))
        guard case let .parsed(txMax) = maxIncoming else {
            return XCTFail("Expected grouped Int64.max to parse")
        }
        XCTAssertEqual(txMax.amount, Int64.max)
        XCTAssertEqual(txMax.balance, Int64.max)

        // Outgoing grouped Int64.max (assumption for "-" / U+2212).
        let maxOutgoing = BankParser.parse(makeNotice(title: "\u{2212} VND 9,223,372,036,854,775,807"))
        guard case let .parsed(txOutMax) = maxOutgoing else {
            return XCTFail("Expected outgoing Int64.max to parse")
        }
        XCTAssertEqual(txOutMax.direction, .outgoing)
        XCTAssertEqual(txOutMax.amount, Int64.max)

        for title in [
            "+ VND 9223372036854775808",
            "+ VND 9,223,372,036,854,775,808",
            "+ VND 99,999,999,999,999,999,999"
        ] {
            let res = BankParser.parse(makeNotice(title: title))
            guard case .needsReview(.invalidTitle) = res else {
                XCTFail("Expected overflow title to require review: \(title)")
                continue
            }
        }

        let balOverflow = BankParser.parse(makeNotice(
            title: "+ VND 1,000",
            body: "Tài khoản: 19000000001111\nSố dư: VND 9,223,372,036,854,775,808\nGiao dich thu"
        ))
        guard case let .parsed(txBal) = balOverflow else {
            return XCTFail("Expected valid title with overflowing balance to still parse")
        }
        XCTAssertEqual(txBal.amount, 1_000)
        XCTAssertNil(txBal.balance)
        XCTAssertEqual(txBal.accountLast4, "1111")
        XCTAssertEqual(txBal.description, "Giao dich thu")
    }

    // MARK: - Bad grouping

    func testBadGroupingVariantsInTitleAndBalance() {
        for title in [
            "+ VND 5,00",
            "+ VND 5,0000",
            "+ VND 1,23,456",
            "+ VND 1.000.000",
            "+ VND 1,000.50",
            "+ VND 5,00,000",
            "- VND 12,34",
            "\u{2212} VND ,100"
        ] {
            let res = BankParser.parse(makeNotice(title: title, body: "Số dư: VND 1,000"))
            guard case .needsReview(.invalidTitle) = res else {
                XCTFail("Expected bad grouping title to require review: \(title)")
                continue
            }
        }

        for body in [
            "Số dư: VND 5,0000",
            "Số dư: VND 1,23,456",
            "Số dư: VND 1.000.000",
            "Số dư: VND 1,000.50",
            "Số dư: VND 1,,000"
        ] {
            let res = BankParser.parse(makeNotice(title: "+ VND 5,000", body: body))
            guard case let .parsed(tx) = res else {
                XCTFail("Expected valid title with bad balance grouping to parse with nil balance: \(body)")
                continue
            }
            XCTAssertNil(tx.balance, "Expected nil balance for malformed grouping: \(body)")
        }
    }

    func testLeadingZeroCommaGroupingIsRejected() {
        // Malformed leading-zero comma grouping (e.g. "0,500", "00,500", "05,000") must not parse as valid VND.
        for title in ["+ VND 0,500", "+ VND 00,500", "+ VND 05,000", "- VND 0,500"] {
            let res = BankParser.parse(makeNotice(title: title, body: "Số dư: VND 1,000"))
            guard case .needsReview(.invalidTitle) = res else {
                XCTFail("Expected leading-zero comma grouping to require review: \(title)")
                continue
            }
        }

        for body in ["Số dư: VND 0,000", "Số dư: VND 0,500", "Số dư: VND 05,000"] {
            let res = BankParser.parse(makeNotice(title: "+ VND 5,000", body: body))
            guard case let .parsed(tx) = res else {
                XCTFail("Expected valid title with malformed leading-zero balance to still parse: \(body)")
                continue
            }
            XCTAssertNil(tx.balance, "Expected nil balance for leading-zero comma grouping: \(body)")
        }
    }

    // MARK: - Fake "Số dư:" text inside description

    func testFakeBalanceTextInsideDescription() {
        let inlineOnly = BankParser.parse(makeNotice(
            title: "+ VND 10,000",
            body: "Tài khoản: 19000000005555\nNGUYEN VAN B chuyen tien Số dư: VND 999,999"
        ))
        guard case let .parsed(tx1) = inlineOnly else {
            return XCTFail("Expected notice with inline fake balance text to parse")
        }
        XCTAssertNil(tx1.balance)
        XCTAssertEqual(tx1.accountLast4, "5555")
        XCTAssertEqual(tx1.description, "NGUYEN VAN B chuyen tien Số dư: VND 999,999")

        let realPlusInline = BankParser.parse(makeNotice(
            title: "+ VND 10,000",
            body: "Tài khoản: 19000000005555\nSố dư: VND 1,234,567\nNoi dung (Số dư: VND 1)"
        ))
        guard case let .parsed(tx2) = realPlusInline else {
            return XCTFail("Expected notice with real balance and inline fake balance to parse")
        }
        XCTAssertEqual(tx2.balance, 1_234_567)
        XCTAssertEqual(tx2.description, "Noi dung (Số dư: VND 1)")

        let injectedLine = BankParser.parse(makeNotice(
            title: "+ VND 10,000",
            body: "Tài khoản: 19000000005555\nSố dư: VND 1,234,567\nChuyen tien\nSố dư: VND 1"
        ))
        guard case let .parsed(tx3) = injectedLine else {
            return XCTFail("Expected notice with duplicate balance lines to still parse")
        }
        XCTAssertNil(tx3.balance)
        XCTAssertEqual(tx3.amount, 10_000)
    }

    // MARK: - Promotions and OTP containing amounts

    func testPromotionsAndOTPContainingAmountsRequireReview() {
        let cases: [(title: String, subtitle: String, body: String)] = [
            (
                "Ưu đãi hoàn tiền + VND 500,000",
                "+ VND 500,000",
                "Nhận ngay + VND 500,000 khi chi tiêu thẻ.\nSố dư: VND 1,000,000"
            ),
            (
                "Nhận ngay 50,000 VND khi mở thẻ",
                "",
                "+ VND 50,000\nSố dư: VND 200,000"
            ),
            (
                "Mã OTP: 123456",
                "",
                "Nhập mã 123456 để xác nhận giao dịch - VND 200,000\nSố dư: VND 5,000,000"
            ),
            (
                "Flash sale - VND 100,000 cho đơn từ VND 500,000",
                "Khuyến mãi",
                "Áp dụng đến cuối tuần"
            ),
            (
                "VND 1,000,000 thưởng giới thiệu bạn bè",
                "",
                "Tài khoản: 19000000000000\nSố dư: VND 2,000,000"
            ),
            (
                "- VND 50,000 khuyến mãi",
                "",
                "Tài khoản: 19000000000000\nSố dư: VND 2,000,000"
            ),
            (
                "+ VND 50,000!",
                "",
                "Số dư: VND 2,000,000"
            )
        ]

        for sample in cases {
            let res = BankParser.parse(makeNotice(
                title: sample.title,
                subtitle: sample.subtitle,
                body: sample.body
            ))
            guard case .needsReview(.invalidTitle) = res else {
                XCTFail("Expected promotion/OTP to require review: \(sample.title)")
                continue
            }
        }
    }

    // MARK: - Missing and malformed balance

    func testMissingOrMalformedBalanceStillParsesTransaction() {
        let bodies = [
            "Tài khoản: 19000000009876\nChuyen tien khong co so du",
            "Tài khoản: 19000000009876\nSố dư:\nChuyen tien khong co so du",
            "Tài khoản: 19000000009876\nSố dư: VND\nChuyen tien khong co so du",
            "Tài khoản: 19000000009876\nSố dư: VND -500\nChuyen tien khong co so du",
            "Tài khoản: 19000000009876\nSố dư: + VND 500\nChuyen tien khong co so du",
            "Tài khoản: 19000000009876\nSố dư: USD 500\nChuyen tien khong co so du"
        ]

        for body in bodies {
            let res = BankParser.parse(makeNotice(title: "+ VND 20,000", body: body))
            guard case let .parsed(tx) = res else {
                XCTFail("Expected valid title with missing/malformed balance to parse: \(body)")
                continue
            }
            XCTAssertEqual(tx.direction, .incoming)
            XCTAssertEqual(tx.amount, 20_000)
            XCTAssertNil(tx.balance, "Expected nil balance for body: \(body)")
            XCTAssertEqual(tx.accountLast4, "9876")
            XCTAssertEqual(tx.description, "Chuyen tien khong co so du")
        }
    }

    // MARK: - 10-minute duplicate boundary and missing balance rule

    func testDuplicateTenMinuteBoundaryWithParsedBalance() {
        XCTAssertEqual(DuplicateRule.window, 600)

        let body = "Tài khoản: 19000000001234\nSố dư: VND 500,000\nChuyen tien gia lap"
        let first = makeNotice(title: "+ VND 50,000", subtitle: "Techcombank", body: body, receivedAt: baseTime)
        guard case let .parsed(tx) = BankParser.parse(first) else {
            return XCTFail("Expected base notice to parse")
        }
        XCTAssertEqual(tx.balance, 500_000)

        for offset in [-600.0, -599.999, 0.0, 599.999, 600.0] {
            let candidate = makeNotice(
                title: "+ VND 50,000",
                subtitle: "Techcombank",
                body: body,
                receivedAt: baseTime.addingTimeInterval(offset)
            )
            XCTAssertTrue(
                DuplicateRule.matches(candidate, previous: first, parsedBalance: tx.balance),
                "Expected duplicate match at offset \(offset)s"
            )
        }

        for offset in [-601.0, -600.001, 600.001, 601.0] {
            let candidate = makeNotice(
                title: "+ VND 50,000",
                subtitle: "Techcombank",
                body: body,
                receivedAt: baseTime.addingTimeInterval(offset)
            )
            XCTAssertFalse(
                DuplicateRule.matches(candidate, previous: first, parsedBalance: tx.balance),
                "Expected no duplicate match at offset \(offset)s"
            )
        }

        let distant = makeNotice(
            title: "+ VND 50,000",
            subtitle: "Techcombank",
            body: body,
            receivedAt: Date.distantFuture
        )
        XCTAssertFalse(DuplicateRule.matches(distant, previous: first, parsedBalance: tx.balance))
    }

    func testDuplicateNeverFlaggedWhenBalanceIsMissing() {
        let body = "Tài khoản: 19000000001234\nChuyen tien khong co so du"
        let first = makeNotice(title: "+ VND 50,000", body: body, receivedAt: baseTime)
        let second = makeNotice(title: "+ VND 50,000", body: body, receivedAt: baseTime.addingTimeInterval(1))

        guard case let .parsed(tx) = BankParser.parse(second) else {
            return XCTFail("Expected notice without balance to parse")
        }
        XCTAssertNil(tx.balance)
        XCTAssertFalse(DuplicateRule.matches(second, previous: first, parsedBalance: tx.balance))
    }

    func testMemoStartingWithTKKeepsAccountAlreadyRead() {
        let notice = BankNotice(source: .techcombank, title: "+ VND 5,000", subtitle: "",
                                body: "Tài khoản: 19000000001234\nSố dư: VND 9,000\nTK chuyen tien",
                                receivedAt: Date(timeIntervalSince1970: 0))
        guard case .parsed(let transaction) = BankParser.parse(notice) else {
            return XCTFail("Expected a parsed transaction")
        }
        XCTAssertEqual(transaction.accountLast4, "1234")
        XCTAssertEqual(transaction.balance, 9_000)
    }
}
