import CashCore
import Foundation
import XCTest

final class LedgerRowTests: XCTestCase {
    typealias Row = LedgerRow<String>
    let date = Date(timeIntervalSince1970: 500_000)

    func giaoDich() -> Row {
        var row = Row(id: "một", receivedAt: date, sourceName: "Ví Mây")
        row.processed = true
        row.amount = 86_500
        row.direction = .outgoing
        row.title = "  Đã chi 86.500 ₫  "
        row.memo = "  Bánh mì  \r\n \n  Đậu đỏ  "
        return row
    }

    func testTrangThaiVaTieuDe() {
        var row = giaoDich()
        XCTAssertEqual(row.ledgerItem.id, "một")
        XCTAssertEqual(row.ledgerItem.date, date)
        XCTAssertEqual(row.ledgerItem.amount, 86_500)
        XCTAssertTrue(row.isCounted)
        XCTAssertFalse(row.needsAttention)
        XCTAssertEqual(row.singleLineMemo(hidingAmounts: false), "Bánh mì Đậu đỏ")
        XCTAssertEqual(row.rowTitle(hidingAmounts: false), "Bánh mì Đậu đỏ")
        row.memo = "  \n "
        XCTAssertNil(row.singleLineMemo(hidingAmounts: false))
        XCTAssertEqual(row.rowTitle(hidingAmounts: false), "Tiền ra")
        row.direction = .incoming
        row.creditKind = .card
        XCTAssertTrue(row.ledgerItem.isRefund)
        XCTAssertEqual(row.rowTitle(hidingAmounts: false), "Tiền vào")
        row.possibleDuplicate = true
        XCTAssertTrue(row.needsAttention)
        XCTAssertFalse(row.needsReview)
        XCTAssertFalse(row.isCounted)
        row.possibleDuplicate = false
        row.processed = false
        XCTAssertTrue(row.needsReview)
        XCTAssertTrue(row.needsAttention)
        XCTAssertFalse(row.isCounted)
        row.amount = nil
        XCTAssertFalse(row.isParsed)
        XCTAssertEqual(row.rowTitle(hidingAmounts: false), "Đã chi 86.500 ₫")
        row.title = " "
        XCTAssertEqual(row.rowTitle(hidingAmounts: false), "Thông báo chưa đọc được")
    }

    func testAnSoTienVaThongBaoChuaDocDuoc() {
        var row = giaoDich()
        row.memo = "  Trà 86.500 ₫ "
        XCTAssertEqual(row.trimmedMemo(hidingAmounts: false), "Trà 86.500 ₫")
        XCTAssertEqual(row.rowTitle(hidingAmounts: true), "Trà ••• ₫")
        row.reviewReason = "Thiếu mẫu"
        XCTAssertTrue(row.isParsed)
        XCTAssertTrue(row.needsReview)
        XCTAssertNil(row.singleLineMemo(hidingAmounts: true))
        XCTAssertEqual(row.rowTitle(hidingAmounts: true), "Thông báo chưa đọc được")
        row.reviewReason = nil
        row.direction = nil
        XCTAssertTrue(row.hidesUnrecognizedNotice(hidingAmounts: true))
        XCTAssertNil(row.trimmedMemo(hidingAmounts: true))
        row.direction = .outgoing
        row.isManual = true
        row.memo = "Bàn 7"
        XCTAssertEqual(row.rowTitle(hidingAmounts: true), "Bàn 7")
    }
}

extension LedgerRowTests {
    func testTimKiemGiuRiengTu() {
        var row = giaoDich()
        row.memo = "Trà 86.500 ₫"
        var search = LedgerQuery(text: " 865 ")
        XCTAssertTrue(search.isActive)
        XCTAssertTrue(search.isSearching)
        XCTAssertTrue(search.matches(row, hidingAmounts: false))
        search.text = "quả 865"
        XCTAssertFalse(search.matches(row, hidingAmounts: false))
        for text in ["865", "−86.500 ₫", "86,500", "86 500", "86.500"] {
            let query = LedgerQuery(text: text)
            XCTAssertTrue(query.matches(row, hidingAmounts: false), text)
            XCTAssertFalse(query.matches(row, hidingAmounts: true), text)
        }
        XCTAssertTrue(LedgerQuery(text: "da chi").matches(row, hidingAmounts: true))
        row.reviewReason = "Mẫu lạ"
        for text in ["Trà", "đã chi"] {
            XCTAssertTrue(LedgerQuery(text: text).matches(row, hidingAmounts: false))
            XCTAssertFalse(LedgerQuery(text: text).matches(row, hidingAmounts: true))
        }
        row.reviewReason = nil
        row.isManual = true
        row.memo = "Bổ sung"
        XCTAssertFalse(LedgerQuery(text: "86.500").matches(row, hidingAmounts: true))
        XCTAssertTrue(LedgerQuery(text: "bo sung").matches(row, hidingAmounts: true))
    }

    func testKetHopTimKiemLoaiVaDanhMuc() {
        var row = giaoDich()
        var query = LedgerQuery(text: " \n ")
        XCTAssertFalse(query.isActive)
        XCTAssertFalse(query.isSearching)
        XCTAssertTrue(query.matches(row, hidingAmounts: true))
        query.category = .uncategorized
        XCTAssertTrue(query.isActive)
        XCTAssertFalse(query.isSearching)
        XCTAssertTrue(query.matches(row, hidingAmounts: true))
        row.categoryID = "banh"
        row.categoryName = "Đồ ngọt"
        XCTAssertFalse(query.matches(row, hidingAmounts: true))
        query.category = .id("banh")
        query.text = "  BANH  MI \n ĐẬU  "
        query.kind = .outgoing
        XCTAssertTrue(query.isSearching)
        XCTAssertTrue(query.matches(row, hidingAmounts: true))
        query.category = .id("tra")
        XCTAssertFalse(query.matches(row, hidingAmounts: true))
        query.category = .id("banh")
        query.kind = .incoming
        XCTAssertFalse(query.matches(row, hidingAmounts: true))
        row.direction = .incoming
        XCTAssertTrue(query.matches(row, hidingAmounts: true))
        query.text = "Bánh nếp"
        XCTAssertFalse(query.matches(row, hidingAmounts: true))
        query.text = "do ngot"
        query.kind = .needsAttention
        XCTAssertFalse(query.matches(row, hidingAmounts: true))
        row.possibleDuplicate = true
        XCTAssertTrue(query.matches(row, hidingAmounts: true))
        query.text = ""
        XCTAssertFalse(query.isSearching)
        XCTAssertTrue(query.isActive)
        row.categoryID = nil
        query.category = .uncategorized
        XCTAssertFalse(query.matches(row, hidingAmounts: false))
        row.possibleDuplicate = false
        row.reviewReason = "Cần xem lại"
        XCTAssertFalse(query.matches(row, hidingAmounts: false))
        XCTAssertTrue(LedgerQuery(kind: .needsAttention).matches(row, hidingAmounts: false))
    }

    func testAttentionLinkCountsEachMatchingRowOnce() {
        var review = Row(id: "a", receivedAt: date, sourceName: "")
        review.reviewReason = "Cần xem lại"
        var duplicate = giaoDich()
        duplicate.possibleDuplicate = true
        var both = Row(id: "b", receivedAt: date, sourceName: "")
        both.possibleDuplicate = true
        var counted = Row(id: "c", receivedAt: date, sourceName: "")
        counted.processed = true
        counted.countedByUser = true

        let query = LedgerQuery(kind: .needsAttention)
        let rows = [review, duplicate, both, counted]
        XCTAssertEqual(rows.filter(\.needsAttention).map(\.id), ["a", "một", "b"])
        XCTAssertEqual(rows.filter { query.matches($0, hidingAmounts: true) }, rows.filter(\.needsAttention))
        XCTAssertTrue(query.matches(duplicate, hidingAmounts: false))
    }

    func testTimTheKhoanNoVaChuyenTien() {
        var row = giaoDich()
        let missing = LedgerQuery(category: .uncategorized)
        row.cardName = "Lá xanh"
        row.otherCardName = "Cánh diều"
        row.transfer = .betweenCards
        XCTAssertFalse(missing.matches(row, hidingAmounts: false))
        for text in ["vi may", "la xanh", "CANH DIEU", "chuyen giua cac the"] {
            XCTAssertTrue(LedgerQuery(text: text).matches(row, hidingAmounts: true), text)
        }
        row.transfer = .payDebt
        row.creditName = "Đồi cỏ"
        XCTAssertFalse(missing.matches(row, hidingAmounts: false))
        XCTAssertEqual(row.rowTitle(hidingAmounts: false), "Trả nợ, Đồi cỏ")
        XCTAssertTrue(LedgerQuery(text: "doi co").matches(row, hidingAmounts: true))
        XCTAssertTrue(LedgerQuery(text: "tra no").matches(row, hidingAmounts: true))
        row.transfer = nil
        row.amount = nil
        XCTAssertFalse(missing.matches(row, hidingAmounts: false))
    }
}

extension LedgerRowTests {
    func testHoanTacBoQuaDoiChieuTuDong() {
        var saved = giaoDich()
        saved.isManual = true
        saved.cardID = "mây"
        saved.otherCardID = "gió"
        saved.transfer = .betweenCards
        var current = saved
        current.syncID = "đồng bộ"
        current.coveredAt = date
        current.matchesEntry = true
        current.possibleDuplicate = true
        current.repeatGroup = "nhóm"
        XCTAssertNotEqual(current, saved)
        XCTAssertTrue(saved.isSameEntry(as: current))
        current.countedByUser = true
        XCTAssertFalse(saved.isSameEntry(as: current))
        current = saved
        current.otherCardID = "mưa"
        XCTAssertFalse(saved.isSameEntry(as: current))
        current = saved
        current.transfer = nil
        XCTAssertFalse(saved.isSameEntry(as: current))
        current = saved
        current.memo = "Đã sửa"
        XCTAssertFalse(saved.isSameEntry(as: current))
        current = saved
        current.creditID = "nắng"
        XCTAssertFalse(saved.isSameEntry(as: current))
        current = saved
        current.isCreditOpening = true
        XCTAssertFalse(saved.isSameEntry(as: current))
        current = saved
        current.categoryID = "ăn"
        XCTAssertFalse(saved.isSameEntry(as: current))
    }

    func testBanNhapGiuNguyenDuLieuKhiKhongSua() {
        var row = giaoDich()
        row.isManual = true
        row.categoryID = "an"
        row.cardID = "lá"
        let draft = row.draft(syncID: "bản nháp")
        XCTAssertEqual(draft.amount, 86_500)
        XCTAssertEqual(draft.direction, .outgoing)
        XCTAssertEqual(draft.date, date)
        XCTAssertEqual(draft.categoryID, "an")
        XCTAssertEqual(draft.content, "  Bánh mì  \r\n \n  Đậu đỏ  ")
        XCTAssertEqual(draft.card, .asset("lá"))
        XCTAssertTrue(row.isUnchanged(by: draft))
        var edit = draft
        edit.content = "Bánh mì"
        XCTAssertFalse(row.isUnchanged(by: edit))
        row.memo = nil
        row.categoryID = nil
        row.otherCardID = "gió"
        row.transfer = .betweenCards
        edit = row.draft(syncID: "chuyển")
        XCTAssertEqual(edit.content, "")
        XCTAssertEqual(edit.targetCardID, "gió")
        XCTAssertTrue(row.isUnchanged(by: edit))
        edit.targetCardID = "mưa"
        XCTAssertFalse(row.isUnchanged(by: edit))
        row.otherCardID = nil
        row.transfer = .borrow
        row.creditKind = .loan
        row.creditID = "đồi"
        row.isCreditOpening = true
        row.direction = .incoming
        edit = row.draft(syncID: "vay")
        XCTAssertEqual(edit.card, .asset("lá"))
        XCTAssertTrue(edit.isCreditOpening)
        XCTAssertTrue(row.isUnchanged(by: edit))
        row.isCreditOpening = false
        row.creditKind = .card
        row.transfer = .payDebt
        row.direction = .outgoing
        XCTAssertEqual(row.draft(syncID: "trả").card, .asset("lá"))
        row.cardID = nil
        row.transfer = nil
        edit = row.draft(syncID: "mua")
        XCTAssertEqual(edit.card, .credit("đồi"))
        XCTAssertTrue(row.isUnchanged(by: edit))
        edit.amount = 1
        XCTAssertFalse(row.isUnchanged(by: edit))
    }

    func testBoSungThongBaoDungTheMacDinh() {
        var row = giaoDich()
        row.reviewReason = "Thiếu thông tin"
        row.direction = nil
        let draft = row.draft(defaultCard: .asset("lá"), syncID: "bổ sung")
        XCTAssertEqual(draft.direction, .outgoing)
        XCTAssertEqual(draft.card, .asset("lá"))
        XCTAssertFalse(row.isUnchanged(by: draft))
        row.isManual = true
        XCTAssertEqual(row.draft(defaultCard: .asset("lá"), syncID: "sửa").card, .none)
    }
}
