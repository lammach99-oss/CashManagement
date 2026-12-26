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

    func testOutgoingAndUnicodeWhitespace() {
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

    func testMoMoBankTransfersAndTopUp() {
        for account in ["***1234", "000000001234"] {
            let body = "Bạn đã chuyển thành công số tiền 20.000 đ đến NGUYEN VAN A (Techcombank), số tài khoản \(account)."
            guard case let .parsed(tx) = parse("Chuyển tiền thành công", body, source: .momo)
            else { return XCTFail() }
            XCTAssertEqual(tx.direction, .outgoing)
            XCTAssertEqual(tx.amount, 20_000)
            XCTAssertEqual(tx.description, "NGUYEN VAN A")
            XCTAssertNil(tx.balance)
            XCTAssertNil(tx.accountLast4)
        }
        let body = "Quý Khách đã nạp thành công số tiền 1.250.000\u{a0}VND từ Ngân hàng Techcombank vào Ví MoMo."
        guard case let .parsed(tx) = parse(" Nạp  tiền\tthành công ".decomposedStringWithCanonicalMapping,
                                           body.decomposedStringWithCanonicalMapping, source: .momo)
        else { return XCTFail() }
        XCTAssertEqual(tx.amount, 1_250_000)
        XCTAssertEqual(tx.direction, .incoming)
        XCTAssertEqual(tx.description, "Nạp tiền từ Techcombank")
        XCTAssertNil(tx.balance)
    }

    func testMoMoReceiverAndBankAllowBusinessNamesWithoutLeakingLongNumbers() {
        for (receiver, bank, expected) in [
            ("CONG TY ABC 123", "MB Bank", "CONG TY ABC 123"),
            ("A & B, J.S.C / 7", "B.2 & C, D/E", "A & B, J.S.C / 7"),
            ("ABC 000000001234", "Techcombank", "ABC ••••1234")
        ] {
            let body = "Bạn đã chuyển thành công số tiền 20.000 đ đến \(receiver) (\(bank)), số tài khoản ***1234."
            guard case let .parsed(tx) = parse("Chuyển tiền thành công", body, source: .momo)
            else { return XCTFail() }
            XCTAssertEqual(tx.amount, 20_000)
            XCTAssertEqual(tx.direction, .outgoing)
            XCTAssertEqual(tx.description, expected)
        }
        for text in ["20.00 đ đến ABC 123", "20.000 đ đến ABC 3.000đ", "20.000đ và 10.000đ đến ABC"] {
            let body = "Bạn đã chuyển thành công số tiền \(text) (MB Bank), số tài khoản ***1234."
            guard case .needsReview(.noTemplate) = parse("Chuyển tiền thành công", body, source: .momo)
            else { return XCTFail() }
        }
    }

    private func paymentBody(_ amount: String, shop: String = "QUAN AN B") -> String {
        "Bạn đã thực hiện thanh toán thành công cho \(shop) với số tiền \(amount). Nhấn để kiểm tra giao dịch ngay bạn nhé."
    }

    func testMoMoUsesOnlyThePaymentFieldAndRequiresTheSameShop() {
        for shop in ["QUAN AN B", "Nạp tiền 22.000 ₫", "Quán với số tiền 1.000đ"] {
            let title = "Thanh toán \(shop) thành công"
            guard case let .parsed(tx) = parse(title, paymentBody("93.000đ", shop: shop), source: .momo)
            else { return XCTFail() }
            XCTAssertEqual(tx.amount, 93_000)
            XCTAssertEqual(tx.direction, .outgoing)
            XCTAssertEqual(tx.description, shop)
        }
        guard case .needsReview(.noTemplate) = parse("Thanh toán C thành công", paymentBody("93.000đ"), source: .momo)
        else { return XCTFail() }
    }

    func testMoMoQuotedMessageIsOnlyMemoText() {
        let sender = "VND-TGTT-NGUYEN VAN A"
        for message in ["NGUYEN VAN A chuyen tien FT00000000000000", "Đã hoàn tiền 30.000đ, thanh toán thất bại"] {
            let body = "Số tiền 20.000 ₫, kèm lời nhắn: \"\(message)\"."
            guard case let .parsed(tx) = parse("Nhận tiền chuyển khoản từ " + sender,
                                               body.decomposedStringWithCanonicalMapping, source: .momo)
            else { return XCTFail() }
            XCTAssertEqual(tx.direction, .incoming)
            XCTAssertEqual(tx.amount, 20_000)
            XCTAssertEqual(tx.description, "\(sender): " + message.replacingOccurrences(of: " FT00000000000000", with: ""))
        }
    }

    func testMoMoMessageHidesReferenceAndAccount() {
        let body = "Số tiền 20.000 ₫, kèm lời nhắn: \"TK 000000001234 FT00000000000000\"."
        guard case let .parsed(tx) = parse("Nhận tiền chuyển khoản từ VND-TGTT-A", body, source: .momo)
        else { return XCTFail() }
        XCTAssertFalse(tx.description.contains("000000001234"))
        XCTAssertFalse(tx.description.contains("FT"))
    }

    func testFailureSuffixIsNotASender() {
        for status in ["thất bại", "không thành công", "đang xử lý", "BỊ TỪ CHỐI", "hoàn tiền"] {
            let body = "Số tiền 50.000 ₫, kèm lời nhắn: \"X\"."
            let title = "Nhận tiền chuyển khoản từ VND-TGTT-X \(status)"
            guard case .needsReview = parse(title, body, source: .momo),
                  case .needsReview = parse("Thanh toán X \(status) thành công",
                                            paymentBody("50.000đ", shop: "X " + status), source: .momo),
                  case .needsReview = parse("Chuyển tiền thành công",
                      "Bạn đã chuyển thành công số tiền 50.000đ đến X \(status) (MB Bank), số tài khoản ***1111.",
                      source: .momo) else { return XCTFail() }
        }
    }

    func testMerchantMemoDoesNotRetainLongNumbers() {
        let digits = String(repeating: "0", count: 12)
        let shop = "X \(digits)"
        guard case let .parsed(tx) = parse("Thanh toán \(shop) thành công",
                                           paymentBody("50.000đ", shop: shop), source: .momo) else { return XCTFail() }
        XCTAssertEqual(tx.description, "X ••••0000")
    }

    func testSplitDigitsDoNotReachSheetMemo() throws {
        for digits in ["0000/0000/0000", "0000.0000.0000", "0000-0000-0000"] {
            let body = "Số tiền 50.000 ₫, kèm lời nhắn: \"Liên hệ \(digits) FT00000000000000\"."
            guard case let .parsed(tx) = parse("Nhận tiền chuyển khoản từ VND-TGTT-X", body, source: .momo)
            else { return XCTFail() }
            XCTAssertEqual(tx.description, "VND-TGTT-X: Liên hệ ••••0000")
            let item = LedgerItem(id: "m", date: Date(), direction: tx.direction, amount: tx.amount,
                                  needsReview: false, possibleDuplicate: false)
            let payload = SheetNotice(id: "m", bank: "MoMo", item: item, memo: tx.description)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
            XCTAssertEqual(fields["memo"] as? String, tx.description)
        }
    }

    func testMoMoRejectsInvalidAmountsAndIncompleteOrConflictingNotices() {
        let title = "Thanh toán QUAN AN B thành công"
        let body = paymentBody("93.000đ")
        for amount in ["0đ", "00đ", "0.500đ", "1.25.000đ", ".000đ", "1234.000đ", "1..000đ", "20,000đ",
                       "20000đ", "1.000.đ", "500 USD", "1.000đ 2.000đ", "9.223.372.036.854.775.808 ₫"] {
            guard case .needsReview(.noTemplate) = parse(title, paymentBody(amount), source: .momo)
            else { return XCTFail("Accepted an invalid amount") }
        }
        guard case .needsReview(.noTemplate) = parse(title, body, source: .momo, subtitle: "Đã hoàn 93.000đ")
        else { return XCTFail("Accepted a conflicting subtitle") }
        for (heading, text) in [
            ("Liên kết thành công!", ""), ("Nạp tiền thành công", body),
            ("Thanh toán QUAN AN B thất bại", body), ("Đã hoàn tiền", body),
            (title, body.replacingOccurrences(of: "thành công", with: "thất bại")),
            (title, body.replacingOccurrences(of: "thành công", with: "đang xử lý")),
            (title, body + " Đã hoàn tiền."), (title, "Ưu đãi hoàn 93.000đ."),
            ("Nhận tiền chuyển khoản từ VND-TGTT-A", "Số tiền 20.000 ₫, kèm lời nhắn: \"A\". Phí 500đ.")
        ] {
            guard case .needsReview(.noTemplate) = parse(heading, text, source: .momo)
            else { return XCTFail("Accepted a conflicting notice") }
        }
    }

    func testMoMoBankShapedTextStillNeedsReview() {
        for title in ["", "+ VND 5,000", "- VND 25"] {
            guard case .needsReview(.noTemplate) = parse(title, "Số dư: VND 20", source: .momo)
            else { return XCTFail() }
        }
    }
}
