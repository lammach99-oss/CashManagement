import CashCore
import Foundation
import XCTest

final class QuickEntryLinkTests: XCTestCase {
    func testEightLinksInDisplayOrder() throws {
        let ids = ["an-uong", "di-lai", "mua-sam", "hoa-don", "nha-o", "giai-tri", "thu-nhap", "khac"]
        XCTAssertEqual(QuickEntryLink.items.map(\.id), ids)
        for (item, id) in zip(QuickEntryLink.items, ids) {
            XCTAssertEqual(item.url.absoluteString, "cashmanagement://entry/\(id)")
            XCTAssertEqual(QuickEntryLink(url: item.url), item)
            if id == "thu-nhap" || id == "khac" {
                XCTAssertNil(item.categoryID)
                XCTAssertEqual(item.direction, id == "thu-nhap" ? .incoming : .outgoing)
            } else {
                let category = try XCTUnwrap(Categories.builtIn.first { $0.id == id })
                XCTAssertEqual(item.direction, .outgoing)
                XCTAssertEqual(item.categoryID, category.id)
                XCTAssertEqual(item.name, category.name)
                XCTAssertEqual(item.symbol, category.symbol)
            }
        }
    }

    func testRejectsAnythingOutsideTheEightCanonicalURLs() throws {
        let prefix = "cashmanagement://entry/"
        if let empty = URL(string: "") { XCTAssertNil(QuickEntryLink(url: empty)) }
        let relative = try XCTUnwrap(URL(string: "hoa-don", relativeTo: URL(string: prefix)))
        XCTAssertNil(QuickEntryLink(url: relative))
        let paths = ["", "unknown", "suc-khoe", "khac-chi", "Hoa-don", "hoa-don/", "hoa-don/more",
                     "hoa-don?amount=1", "hoa-don?id=a&id=b", "hoa-don?", "hoa-don#note", "%68oa-don"]
            + Categories.builtIn.filter { $0.direction == .incoming }.map(\.id)
        for value in paths.map({ prefix + $0 }) + [
            "https://entry/hoa-don", "cashmanagement://other/hoa-don", "cashmanagement://entry",
            "Cashmanagement://entry/hoa-don", "cashmanagement://Entry/hoa-don",
            "cashmanagement://user@entry/hoa-don", "cashmanagement://entry:80/hoa-don"
        ] {
            XCTAssertNil(QuickEntryLink(url: try XCTUnwrap(URL(string: value))), value)
        }
    }
}
