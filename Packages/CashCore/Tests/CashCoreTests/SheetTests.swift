import CashCore
import Foundation
import XCTest

final class SheetTests: XCTestCase {
    func testConnectionStripsFragmentAndAcceptsDomainDeployment() {
        for path in ["macros/s/abc_1-2", "a/macros/example.com/s/abc"] {
            let url = "https://script.google.com/\(path)/exec"
            let connection = SheetConnection(code: " \(url)#sample\n")
            XCTAssertEqual(connection?.url.absoluteString, url)
            XCTAssertEqual(connection?.token, "sample")
        }
    }

    func testRejectsWrongOriginPathOrMissingToken() {
        for host in ["script.google.com.bad", "script.google.com@evil.com", "user@script.google.com",
                     "script.google.com:8080", "script.googleusercontent.com"] {
            XCTAssertNil(SheetConnection(code: "https://\(host)/macros/s/id/exec#sample"))
        }
        let base = "https://script.google.com/macros/s/id/"
        for suffix in ["dev#sample", "exec", "exec# ", "exec/#sample", "exec?x#sample", "exec#a b"] {
            XCTAssertNil(SheetConnection(code: base + suffix))
        }
        XCTAssertNil(SheetConnection(code: "https://script.google.com/macros/s/id/exec#a#b"))
        XCTAssertNil(SheetConnection(code: "http://script.google.com/macros/s/id/exec#sample"))
    }

    func testRedactsMultipleSeparatedNumbersAndKeepsPunctuation() {
        XCTAssertEqual(SheetNotice.redact("A12345678, 012345678. Gửi 012 34.56-78 9!"),
                       "A12345678, ••••5678. Gửi ••••6789!")
        XCTAssertEqual(SheetNotice.redact("001‑23  456.7890 - abc\n123.456"), "••••7890 - abc\n123.456")
    }

    func testSnapshotEncodesPhoneTimeZone() throws {
        let snapshot = SheetPayload(token: "sample", notices: [], assets: [], deletedIDs: [],
                                    timeZone: "America/Los_Angeles")
        let data = try JSONEncoder().encode(snapshot)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["timeZone"] as? String, "America/Los_Angeles")
    }

    func testExportRemovesInlineBalanceAndAccountFieldsOnly() throws {
        let item = LedgerItem(id: "a", date: Date(), direction: .outgoing, amount: 125,
                              needsReview: false, possibleDuplicate: false)
        for (memo, expected) in [
            ("Thanh toán. Số dư: VND 12,345,678", "Thanh toán."),
            ("Gửi tÀi KhOẢn： 12345678\nNhận Tk: 9876543210", "Gửi\nNhận"),
            ("Gửi TK: 123456 khi mua số dưa", "Gửi khi mua số dưa"),
            ("mua số dưa", "mua số dưa")
        ] {
            let row = SheetNotice(id: "a", bank: "Techcombank", item: item, memo: memo)
            let data = try JSONEncoder().encode(row)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["memo"] as? String, expected)
        }
    }

    func testTransferLabelsRespectReviewAndDuplicatePrecedence() throws {
        func labels(_ transfer: Transfer, review: Bool = false, duplicate: Bool = false) throws -> [String] {
            let item = LedgerItem(id: 1, date: Date(), direction: .outgoing, amount: 50,
                                  needsReview: review, possibleDuplicate: duplicate, transfer: transfer)
            let row = SheetNotice(id: "1", bank: "VIB", item: item, memo: nil, category: "Khác")
            let data = try JSONEncoder().encode(row)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return ["status", "category"].compactMap { json[$0] as? String }
        }
        XCTAssertEqual(try labels(.betweenCards), ["Chuyển giữa các thẻ", "Chuyển giữa các thẻ"])
        XCTAssertEqual(try labels(.payDebt), ["Trả nợ", "Trả nợ"])
        XCTAssertEqual(try labels(.borrow), ["Vay thêm", "Vay thêm"])
        XCTAssertEqual(try labels(.lend), ["Cho vay", "Cho vay"])
        XCTAssertEqual(try labels(.collect), ["Thu nợ", "Thu nợ"])
        XCTAssertEqual(try labels(.lend, review: true), ["Cần xem lại", "Khác"])
        XCTAssertEqual(try labels(.payDebt, duplicate: true), ["Có thể trùng", "Khác"])
    }

    func testCreditsEncodeRawKindsOptionalFieldsAndUnixMilliseconds() throws {
        let updated = Date(timeIntervalSince1970: 12.25)
        let credits = [
            SheetCredit(name: "VIB", kind: .card, owed: 50, limit: 100, toPay: 25,
                        due: Date(timeIntervalSince1970: 123), updated: updated),
            SheetCredit(name: "Minh", kind: .lent, owed: 30, updated: updated)
        ]
        let snapshot = SheetPayload(token: "", notices: [], assets: [], deletedIDs: [], credits: credits)
        let data = try JSONEncoder().encode(snapshot)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try XCTUnwrap(json["credits"] as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["kind"] as? String }, ["card", "lent"])
        let card = try XCTUnwrap(rows.first)
        XCTAssertEqual(card["name"] as? String, "VIB")
        XCTAssertEqual(card["owed"] as? Int64, 50)
        XCTAssertEqual(card["limit"] as? Int64, 100)
        XCTAssertEqual(card["toPay"] as? Int64, 25)
        XCTAssertEqual(card["due"] as? Int64, 123000)
        XCTAssertEqual(card["updated"] as? Int64, 12250)
        let lent = try XCTUnwrap(rows.last)
        XCTAssertEqual(Set(lent.keys), ["name", "kind", "owed", "updated"])
    }

    func testSnapshotContainsOnlyAllowedFields() throws {
        let date = Date(timeIntervalSince1970: 123)
        func row(_ id: String, review: Bool = false, duplicate: Bool = false) -> SheetNotice {
            let item = LedgerItem(id: id, date: date, direction: .outgoing, amount: 125,
                                  needsReview: review, possibleDuplicate: duplicate)
            return SheetNotice(id: id, bank: "Techcombank", item: item, memo: "SỐ DƯ： VND 2,345\nGửi 123.456.789",
                               category: review ? nil : "Ăn uống")
        }
        let snapshot = SheetPayload(token: "sample", notices: [row("a"), row("b", review: true),
                                    row("c", duplicate: true)], assets: [
            SheetAsset(name: "Vàng", amount: 42, percent: 100, updated: date)
        ], deletedIDs: ["d"])
        let data = try JSONEncoder().encode(snapshot)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["token", "notices", "assets", "deletedIDs", "timeZone"])
        XCTAssertEqual(json["deletedIDs"] as? [String], ["d"])
        let rows = try XCTUnwrap(json["notices"] as? [[String: Any]])
        XCTAssertEqual(Set(rows[0].keys), ["id", "time", "bank", "direction", "amount", "memo", "status", "category"])
        XCTAssertEqual(rows[0]["category"] as? String, "Ăn uống")
        XCTAssertEqual(rows[1]["category"] as? String, "Chưa phân loại")
        XCTAssertEqual(rows[0]["time"] as? Int64, Int64(123000))
        XCTAssertEqual(rows[0]["memo"] as? String, "Gửi ••••6789")
        XCTAssertEqual(rows[0]["direction"] as? String, "outgoing")
        XCTAssertEqual(rows.compactMap { $0["status"] as? String }, ["Đã tính", "Cần xem lại", "Có thể trùng"])
        XCTAssertNil(rows[1]["memo"])
        XCTAssertNil(rows[1]["amount"])
        XCTAssertEqual(rows[2]["amount"] as? Int64, Int64(125))
        let assets = try XCTUnwrap(json["assets"] as? [[String: Any]])
        XCTAssertEqual(Set(assets[0].keys), ["name", "amount", "percent", "updated"])
        XCTAssertEqual(assets[0]["updated"] as? Int64, Int64(123000))
    }
}
