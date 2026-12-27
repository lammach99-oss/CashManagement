import CashCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import XCTest

final class ScreenReadingTests: XCTestCase {
    private typealias Line = ScreenReading.Line
    private func line(_ text: String, _ y: CGFloat, _ x: CGFloat = 0.1, _ width: CGFloat = 0.35) -> Line {
        Line(text: text, box: CGRect(x: x, y: y, width: width, height: 0.03))
    }

    private func date(_ day: Int, _ month: Int, _ year: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        Prices.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var noticeHeader: [Line] {
        [line("Thông báo", 0.04), line("Ưu đãi / Tương tác / Tin doanh nghiệp", 0.09),
         line("Quan trọng", 0.14)]
    }

    func testNoticePageUsesCaptureTimeAndKeepsWrappedItemsSeparate() {
        let taken = date(1, 1, 2027, 0, 1)
        let lines = noticeHeader + [
            line("phần cuối của mục trước.", 0.18),
            line("Chuyển tiền • 2 phút trước", 0.23), line("•••", 0.23, 0.9, 0.06),
            line("Chuyển tiền thành công", 0.27),
            line("Bạn đã chuyển thành công số tiền", 0.31),
            line("20.000 đ đến NGUYEN VAN A (Techcombank),", 0.35),
            line("số tài khoản ***1234.", 0.39),
            line("Nhận tiền", 0.46), line("• 20:35 Hôm qua", 0.46, 0.53),
            line("Nhận tiền chuyển khoản từ", 0.50), line("VND-TGTT-MAU", 0.54),
            line("Số tiền 35.000 đ, kèm lời nhắn:", 0.58), line("\"Mẫu\".", 0.62),
            line("Thanh toán • 17:05 24/12", 0.70),
            line("Mẫu chưa hỗ trợ", 0.74), line("Nội dung khác.", 0.78),
            line("Chuyển tiền • 12:00 23/12", 0.89),
            line("Chuyển tiền thành công", 0.93), line("Bạn đã chuyển", 0.98)
        ]
        let expected: [ScreenReading.Notice] = [
            .init(title: "Chuyển tiền thành công",
                  body: "Bạn đã chuyển thành công số tiền 20.000 đ đến NGUYEN VAN A (Techcombank), số tài khoản ***1234.",
                  date: date(31, 12, 2026, 23, 59)),
            .init(title: "Nhận tiền chuyển khoản từ VND-TGTT-MAU",
                  body: "Số tiền 35.000 đ, kèm lời nhắn: \"Mẫu\".", date: date(31, 12, 2026, 20, 35)),
            .init(title: "Mẫu chưa hỗ trợ", body: "Nội dung khác.", date: date(24, 12, 2026, 17, 5))
        ]
        for input in [lines, lines.shuffled(), Array(lines.reversed())] {
            XCTAssertEqual(ScreenReading.read(input, capturedAt: taken), .notices(expected))
        }
        for item in expected.prefix(2) {
            guard let input = item.input, case .parsed = BankParser.parse(input) else { return XCTFail("wrapped notice") }
        }
    }

    func testWrappedSharedFundTitle() {
        let page = noticeHeader + [
            line("Thanh toán • 1 phút trước", 0.20), line("Mây đã thanh toán dịch vụ", 0.25),
            line("bằng tiền Quỹ", 0.30), line("Giao dịch thanh toán 38.000 ₫", 0.35),
            line("bằng quỹ Dã ngoại thành công.", 0.40)
        ]
        XCTAssertEqual(ScreenReading.read(page, capturedAt: date(3, 2, 2027, 12)), .notices([
            .init(title: "Mây đã thanh toán dịch vụ bằng tiền Quỹ",
                  body: "Giao dịch thanh toán 38.000 ₫ bằng quỹ Dã ngoại thành công.",
                  date: date(3, 2, 2027, 11, 59))
        ]))
    }

    func testNoticePageRejectsInvalidTimesAndPartialItems() {
        let taken = date(26, 12, 2026, 10, 30)
        func read(_ time: String, body: String = "Mẫu.") -> ScreenReading? {
            let lines = noticeHeader + [line("Chuyển tiền • " + time, 0.28), line("Tiêu đề", 0.33),
                                        line(body, 0.38)]
            return ScreenReading.read(lines.shuffled(), capturedAt: taken)
        }
        for time in ["", "??:30", "25:00 Hôm qua", "11:00 26/12", "10:00 27/12",
                     "10:00 31/11", "10:00 29/02", "10:00 01/01/2027", "1 phút sau"] {
            XCTAssertEqual(read(time), .notices([]), time)
        }
        XCTAssertEqual(read("1 phút trước", body: ""), .notices([]))
        for (stamp, slack) in [("1 phút trước", 0.0), ("2 giờ trước", 3600)] {
            guard case let .notices(items)? = read(stamp, body: "Nội dung.") else { return XCTFail(stamp) }
            XCTAssertEqual(items.map(\.slack), [slack])
        }
        XCTAssertEqual(read("1 phút trước", body: "Bạn đã chuyển…"), .notices([]))
        XCTAssertEqual(read("1 phut truoc"), .notices([
            .init(title: "Tiêu đề", body: "Mẫu.", date: date(26, 12, 2026, 10, 29))
        ]))
        XCTAssertEqual(ScreenReading.read(noticeHeader), .notices([]))
        XCTAssertNil(ScreenReading.read([line("Thông báo", 0.65)]))
    }

    func testUnreadableStampDoesNotJoinTwoItems() {
        let lines = noticeHeader + [
            line("Chuyển tiền • 1 phút trước •••", 0.21), line("Mục đầu", 0.25), line("Nội dung.", 0.29),
            line("Chuyển tiền", 0.36), line("Thiếu thời gian", 0.40), line("Nội dung.", 0.44),
            line("Chuyển tiền • 25:10 Hôm qua", 0.50), line("Sai giờ", 0.54), line("Nội dung.", 0.58),
            line("Nạp tiền • 16:05 24/12", 0.66), line("Thiếu nội dung", 0.70),
            line("Chuyển tiền • 12:00 23/12", 0.80), line("Chuyển tiền thành công", 0.84),
            line("Bạn đã chuyển thành công số tiền", 0.88), line("20.000 đ đến MAU", 0.92)
        ]
        XCTAssertEqual(ScreenReading.read(lines.shuffled(), capturedAt: date(26, 12, 2026, 11)),
                       .notices([.init(title: "Mục đầu", body: "Nội dung.", date: date(26, 12, 2026, 10, 59))]))
    }

    func testMoMoPageMatchesExistingNoticesOnlyOnce() throws {
        typealias Ledger = Posting<Int>
        let now = date(1, 1, 2027, 12)
        func row(_ id: Int, _ offset: Int, _ direction: Direction = .outgoing,
                 source: BankSource = .momo, body: String = "Mẫu") -> Ledger.Row {
            let time = now.addingTimeInterval(Double(offset))
            var value = Ledger.Row(id: id, date: time, amount: 20_000, direction: direction)
            value.notice = BankNotice(source: source, title: "Mẫu", subtitle: "", body: body, receivedAt: time)
            value.arrivedAt = time
            return value
        }
        let page = [row(1, -120), row(2, 0)]
        var ledger = Ledger(cards: [.init(id: 20, role: .cash, typed: 100_000,
                                          updatedAt: now.addingTimeInterval(-60))])
        XCTAssertTrue(ledger.moMoMatches(in: page).existing.isEmpty)
        try ledger.apply(.notices(page), now: now)
        XCTAssertEqual(ledger.wallet(20)?.amount, 80_000)
        XCTAssertEqual(ledger.rows[1]?.arrivedAt, page[0].date)
        XCTAssertEqual(ledger.moMoMatches(in: page).existing, [1, 2])
        XCTAssertEqual(ledger.moMoMatches(in: [row(3, -90), row(4, 30), row(5, 900)]).existing, [3, 4])
        let push = Ledger(rows: [row(6, 70)])
        XCTAssertEqual(push.moMoMatches(in: page).existing, [2])
        XCTAssertEqual(push.moMoMatches(in: [row(7, 70, body: "Khác"), row(8, 60)]).existing, [8])
        XCTAssertTrue(push.moMoMatches(in: [row(7, 671), row(8, 70, .incoming)]).existing.isEmpty)
        XCTAssertTrue(Ledger(rows: [row(9, 0, source: .techcombank)]).moMoMatches(in: page).existing.isEmpty)
        // The first item can use either push. Only the later push fits the second item.
        let overlapping = Ledger(rows: [row(6, -590), row(7, 0)])
        XCTAssertEqual(overlapping.moMoMatches(in: [row(1, 0), row(2, 590)]).existing, [1, 2])
        // Saved 50 minutes before the hour that "2 giờ trước" computes: the hour is too imprecise to skip silently.
        let earlier = Ledger(rows: [row(6, -3000)])
        XCTAssertTrue(earlier.moMoMatches(in: [row(1, 0)]).existing.isEmpty)
        XCTAssertEqual(earlier.moMoMatches(in: [row(1, 0)], slack: [1: 3600]).possible, [1])
        XCTAssertTrue(Ledger(rows: [row(6, 700)]).moMoMatches(in: [row(1, 0)], slack: [1: 3600]).existing.isEmpty)
    }

    func testBalanceUsesOnlyTheVisibleTotal() {
        let header = [line("Trung Tâm Tài Chính", 0.06), line("Tài sản", 0.12),
                      line("Phải trả", 0.12, 0.55), line("Tổng tài sản hôm nay", 0.2)]
        let below = [line("So với 14/08/2026", 0.31), line("215.000đ", 0.36),
                     line("Quỹ nhỏ", 0.5), line("150.000đ", 0.5, 0.6),
                     line("Quỹ lớn", 0.6), line("310.000đ", 0.6, 0.6), line("Các tài sản còn lại", 0.7)]
        for value in ["728.432đ", "728.432đ Q", "728.432₫◉", "728.432 VND >"] {
            check(header + [line(value, 0.25)] + below, .balance(amount: 728_432))
        }
        check(header + [line("728.432đ", 0.25), line("O", 0.25, 0.52)] + below, .balance(amount: 728_432))
        check(header + [line("0đ", 0.25), line("◉", 0.29)] + below, .balance(amount: 0))
        for value in ["******", "******đ", "728.43đ", "728.432đ 1", ""] {
            let page = header + [line(value, 0.25)] + below
            XCTAssertNil(ScreenReading.read(page))
            XCTAssertTrue(ScreenReading.amounts(page).isEmpty)
        }
        XCTAssertNil(ScreenReading.read(header + [line("Tổng phải trả", 0.15), line("728.432đ", 0.25)]))
        XCTAssertNil(ScreenReading.read(header + [line("Tổng phải trả hôm nay", 0.22), line("728.432đ", 0.26)]))
    }

    func testAmountChoicesUsePositionAndDeduplicateLabelAndValue() {
        let page = [
            line("Tiền ví", 0.1), line("Tiết kiệm", 0.1, 0.58),
            line("32.000", 0.15), line("VND 32,000", 0.15, 0.6),
            line("Nhóm", 0.24, 0.02, 0.14), line("Số dư", 0.24, 0.2, 0.2),
            line("140.500 ₫", 0.241, 0.6), line("Số dư: 140.500đ", 0.31),
            line("Còn lại: 0 VND", 0.39), line("0", 0.50), line("₫", 0.50, 0.46, 0.04),
            line("9,876,543", 0.64), line("Quỹ 2: 200đ", 0.75)
        ]
        let expected: [ScreenReading.Amount] = [
            .init(label: "Tiền ví", value: 32_000), .init(label: "Tiết kiệm", value: 32_000),
            .init(label: "Số dư", value: 140_500), .init(label: "Còn lại", value: 0),
            .init(label: nil, value: 0), .init(label: nil, value: 9_876_543), .init(label: "Quỹ 2", value: 200)
        ]
        XCTAssertEqual(ScreenReading.amounts(page.shuffled()), expected)
        let many = (1...14).map { line("\($0)đ", CGFloat($0) / 16) }
        XCTAssertEqual(ScreenReading.amounts(many.shuffled()).map(\.value), (1...12).map { Int64($0) })
    }

    func testAmountLabelsSurviveSplitCurrencyAndStaggeredColumns() {
        let page = [line("Ví phụ", 0.1), line("Khác", 0.135, 0.6),
                    line("25.000đ", 0.17), line("Tiền gửi", 0.3, 0.05, 0.25),
                    line("VND", 0.3, 0.5, 0.08), line("42000", 0.3, 0.6)]
        XCTAssertEqual(ScreenReading.amounts(page.shuffled()), [
            .init(label: "Ví phụ", value: 25_000), .init(label: "Tiền gửi", value: 42_000)
        ])
    }

    func testAmountChoicesRejectNonMoneyAndMalformedNumbers() {
        for text in ["0", "2027", "Số dư 12345", "10/02/2027", "23:40", "31.12.2026", "1.234%",
                     "12,345 %", "**** 1234", "0000 0000 0000 0000", "Số thẻ: 123.456.789",
                     "0000.000.000", "+84 100.000.000", "Điện thoại 123.456.789", "******",
                     "50.00đ", "1.000,000", "10 200.000đ", "Số dư 10 200.000đ", "-10.000đ", "9999999999999đ"] {
            XCTAssertTrue(ScreenReading.amounts([line(text, 0.3)]).isEmpty, text)
        }
        for text in ["Số dư: - 50.000đ", "Số dư − 50.000đ", "STK: 123.456.789", "TK 123.456.789"] {
            XCTAssertTrue(ScreenReading.amounts([line(text, 0.3)]).isEmpty, text)
        }
        XCTAssertTrue(line("Giao dịch thành công", 0.5).isReceiptTitle)
        XCTAssertTrue(ScreenReading.amounts([line("1.234", 0.3), line("%", 0.3, 0.46)]).isEmpty)
        XCTAssertTrue(ScreenReading.amounts([line("+84", 0.3), line("100.000.000", 0.3, 0.46)]).isEmpty)
        XCTAssertTrue(ScreenReading.amounts([line("10", 0.3), line("200.000đ", 0.3, 0.46)]).isEmpty)
    }

    private var summary: [Line] {
        [line("Số dư khả dụng", 0.1), line("đ12.500.000", 0.15),
         line("Tổng hạn mức 20.000.000 >", 0.23), line("Hóa đơn cần thanh toán", 0.32),
         line("đ1.250.000", 0.37), line("Ngày đến hạn 11 tháng 01 2027", 0.45),
         line("Hạn mức lên đến 100tr", 0.52), line("900.000.000 đ", 0.58)]
    }

    private var columns: [Line] {
        [line("Số dư hiện tại", 0.22), line("VND 894,000", 0.27),
         line("Hạn mức khả dụng:", 0.33), line("VND 35,000,000", 0.38),
         line("Thanh toán đến hạn", 0.22, 0.55), line("VND 0", 0.27, 0.62, 0.13),
         line("25 Dec 2026", 0.33, 0.55), line("7,000", 0.27, 0, 0.05),
         line("VND 4", 0.27, 0.96, 0.04), line("Ưu đãi", 0.48), line("VND 99,000,000", 0.53)]
    }

    private var receipt: [Line] {
        [line("Giao dịch thành công", 0.1), line("50.000 đ", 0.16),
         line("11:05 - 26/12/2026 - Mã giao dịch: #100000000001 >", 0.23, 0.05, 0.9),
         line("Từ", 0.32), line("Ví mẫu", 0.37), line("Tới", 0.49), line("Quầy mẫu", 0.54)]
    }

    private func check(_ lines: [Line], _ expected: ScreenReading, file: StaticString = #filePath, at: UInt = #line) {
        for input in [lines, Array(lines.reversed()), lines.shuffled()] {
            XCTAssertEqual(ScreenReading.read(input), expected, file: file, line: at)
            let folded = input.map { Line(text: $0.text.folding(options: .diacriticInsensitive, locale: nil), box: $0.box) }
            if case .debt = expected {
                XCTAssertEqual(ScreenReading.read(folded), expected, file: file, line: at)
            }
            let nfd = input.map { Line(text: $0.text.decomposedStringWithCanonicalMapping, box: $0.box) }
            XCTAssertEqual(ScreenReading.read(nfd), expected, file: file, line: at)
        }
    }

    private func pixels(_ text: String, _ x: CGFloat, _ y: CGFloat, _ right: CGFloat, _ bottom: CGFloat,
                        width: CGFloat = 921, height: CGFloat = 2000) -> Line {
        Line(text: text, box: CGRect(x: x / width, y: y / height, width: (right - x) / width, height: (bottom - y) / height))
    }

    private func requireEach(_ indices: [Int], in lines: [Line], file: StaticString = #filePath, at: UInt = #line) {
        for index in indices {
            var missing = lines
            missing.remove(at: index)
            XCTAssertNil(ScreenReading.read(missing), "Missing line \(index)", file: file, line: at)
        }
    }

    // Vision boxes in thousandths. Share identical observations across runs, including the unrelated rows.
    private var visionPages: [(expected: ScreenReading, lines: [Line])] {
        func box(_ text: String, _ x: CGFloat, _ y: CGFloat, _ right: CGFloat, _ bottom: CGFloat) -> Line {
            pixels(text, x, y, right, bottom, width: 1000, height: 1000)
        }
        let rows = [
            box("<", 45, 86, 70, 101), box("Số dư khả dụng", 49, 137, 312, 161), box("₫14.081.670", 37, 174, 516, 213),
            box("Tổng hạn mức 20.000.000", 45, 218, 524, 239), box("DN", 708, 190, 754, 199),
            box("Quét mã", 762, 182, 912, 199), box("Hóa đơn cần thanh toán", 62, 268, 408, 282),
            box("₫3.128.632", 58, 291, 337, 318), box("• Ngày đến hạn 12 tháng 01 2027", 62, 329, 570, 347),
            box("Thanh toán ngay", 608, 299, 891, 318), box("Còn 11 ngày nữa hóa đơn sẽ quá hạn", 129, 375, 750, 395),
            box("Vui lòng thanh toán sớm nhất có thể để tránh phát sinh", 125, 398, 912, 418),
            box("phí trả chậm và đảm bảo dịch vụ không bị gián đoạn.", 129, 416, 883, 435),
            box("Es Hóa đơn của tôi >", 91, 481, 462, 505), box("Giao dịch >", 587, 481, 850, 503),
            box("Ví mẫu", 62, 590, 216, 610), box("Tiền Nhanh", 58, 607, 229, 626),
            box("Thanh Toán", 287, 588, 466, 608), box("tại Cửa Hàng", 278, 603, 479, 626),
            box("Nạp Thẻ &", 537, 590, 692, 611), box("Dịch Vụ", 549, 603, 683, 626),
            box("CiCH Mới", 820, 545, 966, 574), box("Kiếm tra Điểm", 745, 592, 954, 608),
            box("tín dụng CIC", 758, 604, 950, 623), box("<", 45, 86, 66, 101), box("ON", 708, 190, 754, 199),
            box("Quét mã", 758, 182, 912, 199), box("Còn 11 ngày nữa hóa đơn sẽ quá hạn", 129, 376, 750, 395),
            box("Vui lòng thanh toán sớm nhất có thể để tránh phát sinh", 125, 399, 912, 418),
            box("Es Hóa đơn của tôi >", 91, 483, 462, 504), box("Ví mẫu", 62, 591, 216, 610),
            box("Tiền Nhanh", 58, 608, 229, 626), box("Thanh Toán", 287, 589, 466, 608),
            box("tại Cửa Hàng", 279, 604, 479, 625), box("Nạp Thẻ &", 537, 591, 691, 610),
            box("Dịch Vụ", 549, 604, 683, 626), box("(ICH Mới", 820, 544, 962, 573),
            box("Kintra Đim", 745, 593, 954, 608), box("tín dụng CIC", 758, 604, 950, 625),
            box("Kin tr Đim", 745, 593, 954, 608), box("<", 41, 87, 66, 103), box("Số dư khả dụng", 50, 137, 315, 159),
            box("₫14.081.670", 44, 175, 517, 212), box("Tổng hạn mức 20.000.000>", 50, 218, 529, 240),
            box("G Quét mã", 709, 178, 915, 202), box("Hóa đơn cần thanh toán", 59, 268, 406, 283),
            box("₫3.128.632", 62, 292, 337, 317), box("C Ngày đến hạn 12 tháng 01 2027", 66, 329, 570, 347),
            box("Thanh toán ngay", 611, 298, 893, 317), box("• Còn 11 ngày nữa hóa đơn sẽ quá hạn", 85, 375, 750, 395),
            box("Vui lòng thanh toán sớm nhất có thể để tránh phát sinh", 129, 399, 911, 418),
            box("phí trả chậm và đảm bảo dịch vụ không bị gián đoạn.", 129, 416, 883, 434),
            box("Es Hóa đơn của tôi >", 94, 483, 460, 504), box("E Giao dịch >", 592, 480, 851, 504),
            box("Ví mẫu", 62, 592, 214, 609), box("Tiền Nhanh", 59, 608, 224, 623),
            box("Thanh Toán", 290, 592, 463, 607), box("tại Cửa Hàng", 283, 608, 473, 626),
            box("Nạp Thẻ &", 539, 591, 694, 609), box("Dịch Vụ", 564, 610, 678, 624), box("Mới", 892, 549, 949, 561),
            box("Kiểm tra Điếm", 753, 590, 956, 608), box("tin dụng CIC", 769, 610, 946, 626),
            box("Số dư khả dụng", 50, 137, 315, 160), box("₫14.081.670", 43, 175, 514, 212),
            box("Tổng hạn mức 20.000.000>", 50, 218, 526, 239), box("Quét mã", 706, 178, 915, 202),
            box("₫3.128.632", 62, 293, 337, 317), box("Thanh toán ngay", 611, 299, 889, 318),
            box("Vui lòng thanh toán sớm nhất có thể để tránh phát sinh", 129, 399, 908, 418),
            box("phí trả chậm và đảm bảo dịch vụ không bị gián đoạn.", 129, 417, 883, 436),
            box("'Es Hóa đơn của tôi >", 97, 483, 460, 504), box("S Giao dịch >", 593, 483, 848, 504),
            box("Ví mẫu", 63, 593, 214, 609), box("Nạp Thẻ &", 539, 591, 690, 609), box("Dịch Vụ", 564, 610, 675, 626),
            box("CiCB MỚi", 826, 547, 952, 571), box("Kiểm tra Điểm", 750, 591, 955, 607),
            box("tín dụng CIC", 766, 610, 946, 626), box("a Quét mã", 706, 178, 915, 202),
            box("Trung Tâm Tài Chính", 116, 82, 529, 105), box("Tài sản", 341, 139, 458, 155),
            box("Phải trả", 529, 139, 654, 155), box("Tổng tài sản hôm nay", 299, 176, 691, 199),
            box("482.086đ •", 278, 211, 717, 249), box("So với 22/12/2026^* 364.000đ", 50, 285, 541, 303),
            box("Qu", 124, 335, 183, 353), box("Qu", 125, 397, 183, 412), box("Thu gọn ^", 787, 287, 933, 301),
            box("469.162đ ›", 712, 335, 920, 355), box("T 364.000đ", 733, 358, 887, 370),
            box("9.099đ >", 754, 395, 920, 414), box("Túi mẫu", 125, 458, 349, 477), box("2.626đ >", 749, 457, 925, 480),
            box("Các tài sản còn lại", 70, 523, 408, 545), box("1.199đ >", 758, 523, 920, 545),
            box("--", 837, 550, 883, 564), box("An tâm Gửi tiết kiệm 9 tháng", 54, 604, 487, 624),
            box("Lãi suất 8.5%/năm", 54, 625, 391, 647), box("Gửi ngay", 774, 617, 916, 633),
            box("482.086đ •", 278, 211, 721, 249), box("So với 22/12/2026~ 364.000đ", 50, 285, 541, 303),
            box("Qu", 125, 335, 187, 353), box("Thu gọn ^", 787, 287, 937, 301), box("T 364.000đ", 733, 358, 891, 370),
            box("9.099đ ›", 754, 395, 920, 414), box("Túi mẫu", 124, 458, 350, 478), box("2.626đ ›", 749, 455, 929, 482),
            box("An tâm Gửi tiết kiệm 9 tháng", 54, 604, 487, 623), box("Lãi suất 8.5%/năm", 54, 625, 391, 646),
            box("Gửi ngay", 774, 617, 920, 633), box("So với 22/12/2026 ~* 364.000đ", 50, 285, 541, 303),
            box("Trung Tâm Tài Chính", 119, 82, 533, 104), box("Tài sản", 347, 139, 460, 154),
            box("Phải trả", 532, 139, 653, 154), box("Tổng tài sản hôm nay", 302, 177, 694, 199),
            box("482.086đ ®", 280, 212, 725, 249), box("So với 22/12/2026 ~ 364.000đ", 53, 286, 539, 303),
            box("Qu'", 129, 338, 186, 351), box("Qu'", 129, 398, 182, 411), box("Túi mẫu", 126, 456, 353, 476),
            box("Các tài sản còn lại", 72, 524, 406, 545), box("Thu gọn ^", 791, 288, 937, 301),
            box("469.162đ>", 719, 333, 937, 355), box("T 364.000đ", 731, 359, 889, 372),
            box("9.099đ ›", 756, 393, 927, 414), box("--", 851, 422, 892, 434), box("2.626đ›", 753, 458, 924, 480),
            box("--", 851, 488, 892, 498), box("1.199đ >", 763, 524, 924, 545), box("--", 845, 553, 883, 561),
            box("An tâm Gửi tiết kiệm 9 tháng", 53, 602, 489, 624), box("Lãi suất 8.5%/năm", 56, 626, 394, 647),
            box("Gửi ngay", 778, 619, 921, 635), box("Tài sản", 347, 139, 457, 154), box("Phải trả", 533, 139, 652, 154),
            box("Tổng tài sản hôm nay", 302, 178, 694, 199), box("482.086đ®", 280, 212, 722, 249),
            box("So với 22/12/2026 ~ 364.000đ", 53, 286, 536, 305), box("Qu", 129, 398, 182, 412),
            box("Túi mẫu", 126, 457, 350, 477), box("Thu gọn ^", 788, 288, 933, 301),
            box("469.162đ>", 715, 333, 924, 355), box("T 364.000đ", 728, 360, 889, 372),
            box("9.099đ >", 753, 395, 924, 414), box("2.626đ›", 753, 459, 924, 479),
            box("Các tài sản còn lại", 72, 524, 403, 545), box("1.199đ>", 760, 524, 921, 545),
            box("An tâm Gửi tiết kiệm 9 tháng", 53, 604, 485, 623), box("Lãi suất 8.5%/năm", 56, 627, 391, 646),
            box("Gửi ngay", 778, 619, 919, 635), box("482.086đ ®", 280, 212, 722, 249), box("--", 851, 486, 892, 499),
            box("1.199đ >", 760, 524, 921, 545), box("--", 845, 553, 883, 562), box("₫14.081.670", 43, 175, 517, 212),
            box("B Quét mã", 706, 178, 914, 202), box("\"Es Hóa đơn của tôi >", 97, 484, 460, 504),
            box("Nạp Thẻ &", 539, 590, 694, 609), box("Mới", 895, 549, 949, 561), box("B, Quét mã", 706, 178, 914, 202),
            box("$ Giao dịch >", 592, 483, 848, 503), box("CCB", 826, 553, 895, 571), box("Mới", 886, 549, 949, 561),
            box("482.086d ®", 280, 213, 725, 249), box("469.162đ›", 719, 333, 933, 355),
            box("2.626đ ›", 753, 459, 924, 479), box("--", 851, 488, 892, 500), box("Phải trả", 532, 138, 653, 154),
            box("Qu'", 129, 398, 186, 412), box("Thu gọn ^", 788, 289, 933, 301),
            box("Lãi suất 8.5%/năm", 56, 627, 388, 646), box("482.086₫ ®", 280, 212, 722, 249),
            box("469.162đ >", 715, 333, 924, 355), box("--", 851, 485, 895, 501),
        ]
        let debt = ScreenReading.debt(owed: 5_918_330, limit: 20_000_000, toPay: 3_128_632, due: date(12, 1, 2027))
        let total = ScreenReading.balance(amount: 482_086)
        let pages: [(ScreenReading, [Int])] = [
            (debt, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23]),
            (debt, [24, 1, 2, 3, 25, 26, 6, 7, 8, 9, 27, 28, 12, 29, 14, 30, 31, 32, 33, 34, 35, 36, 37, 38]),
            (debt, [24, 1, 2, 3, 25, 26, 6, 7, 8, 9, 27, 28, 12, 29, 14, 30, 31, 32, 33, 34, 35, 36, 39, 38]),
            (debt, [40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62]),
            (debt, [63, 64, 65, 66, 45, 67, 47, 68, 49, 69, 70, 71, 72, 73, 55, 56, 57, 74, 75, 76, 77, 78]),
            (debt, [63, 64, 65, 79, 45, 67, 47, 68, 49, 69, 70, 71, 72, 73, 55, 56, 57, 74, 75, 76, 77, 78]),
            (total, [80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99]),
            (total, [80, 81, 82, 83, 100, 101, 102, 87, 103, 89, 104, 105, 106, 107, 94, 95, 96, 108, 109, 110]),
            (total, [80, 81, 82, 83, 100, 111, 102, 87, 103, 89, 104, 105, 106, 107, 94, 95, 96, 108, 109, 110]),
            (total, [112, 113, 114, 115, 116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129, 130, 131, 132, 133]),
            (total, [112, 134, 135, 136, 137, 138, 118, 139, 140, 141, 142, 143, 144, 126, 145, 146, 147, 148, 149, 150]),
            (total, [112, 134, 135, 136, 151, 138, 118, 139, 140, 146, 141, 142, 143, 144, 126, 145, 152, 153, 154, 148, 149, 150]),
            (debt, [40, 41, 155, 43, 156, 45, 46, 47, 48, 49, 50, 51, 157, 53, 54, 55, 56, 57, 158, 59, 159, 61, 62]),
            (debt, [63, 64, 65, 160, 45, 67, 47, 68, 49, 69, 70, 71, 161, 54, 55, 56, 57, 74, 75, 162, 163, 77, 78]),
            (total, [112, 113, 114, 115, 164, 117, 118, 119, 120, 121, 122, 165, 124, 125, 126, 166, 167, 129, 130, 131, 132, 133]),
            (total, [112, 134, 168, 136, 137, 138, 118, 169, 140, 170, 142, 143, 144, 126, 145, 146, 147, 148, 171, 150]),
            (total, [112, 134, 168, 136, 172, 138, 118, 169, 140, 146, 170, 173, 143, 144, 126, 166, 174, 153, 154, 148, 171, 150]),
        ]
        return pages.map { expected, indices in (expected, indices.map { rows[$0] }) }
    }

    func testVisionPagesAndEverySingleDroppedLine() {
        for (expected, lines) in visionPages {
            XCTAssertEqual(ScreenReading.read(lines), expected)
            for index in lines.indices {
                var page = lines
                let removed = page.remove(at: index).text
                let result = ScreenReading.read(page)
                switch expected {
                case .balance:
                    let required = removed.hasPrefix("Tổng tài sản") || removed.hasPrefix("482.086")
                    XCTAssertEqual(result, required ? nil : expected)
                case .debt(let owed, let limit, let bill, let due):
                    if removed.hasPrefix("Số dư") || removed.hasPrefix("Tổng hạn") || removed.contains("14.081.670") {
                        XCTAssertNil(result)
                    } else {
                        let lostBill = removed.hasPrefix("Hóa đơn cần") || removed.contains("3.128.632")
                        XCTAssertEqual(result, .debt(owed: owed, limit: limit, toPay: lostBill ? nil : bill,
                                                     due: removed.contains("Ngày đến hạn") ? nil : due))
                    }
                default: XCTFail("Unexpected fixture")
                }
            }
        }
    }

    func testVisionSlipsAloneAndInPairs() {
        let pages = visionPages
        let (expected, lines) = pages[0]
        let labels = [(1, "Số dư khả dụng", ""), (3, "Tổng hạn mức", "20.000.000"),
                      (6, "Hóa đơn cần thanh toán", ""), (8, "Ngày đến hạn", "12 tháng 01 2027")]
        var changes = [(Int, String)]()
        for (index, label, tail) in labels {
            let suffix = tail.isEmpty ? "" : " " + tail
            for space in label.indices where label[space] == " " {
                var joined = label
                joined.remove(at: space)
                changes.append((index, joined + suffix))
            }
            let compact = label.filter { $0 != " " }
            for variant in [compact, String(label.dropLast()), String(label.dropLast()) + "x", label + "x"] {
                changes.append((index, variant + tail))
            }
            for icon in ["C", "•", "(i)", "©", "1", "[?]"] {
                changes.append((index, icon + " " + label + suffix))
            }
        }
        changes.append((6, "Hóa đơn cầ thanh toán"))
        for sign in [">", "›", ")", "", "•", "®"] {
            changes.append((3, "Tổng hạn mức20.000.000" + sign))
            changes.append((2, "₫14.081.670 " + sign))
            changes.append((7, "₫3.128.632" + sign))
        }
        for (offset, change) in changes.enumerated() {
            let (index, text) = change
            var page = lines
            page[index] = Line(text: text, box: lines[index].box)
            XCTAssertEqual(ScreenReading.read(page), expected, "Slip \(offset)")
            for (other, replacement) in changes.prefix(offset) where index != other {
                var pair = page
                pair[other] = Line(text: replacement, box: lines[other].box)
                XCTAssertEqual(ScreenReading.read(pair), expected, "Slip \(offset) with line \(other)")
            }
        }
    }

    func testSeededLabelEditsNeverChangeFigures() {
        var seed: UInt64 = 0x51_7A_2D
        func pick(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 32) % UInt64(count))
        }
        let labels = ["Số dư khả dụng", "Tổng hạn mức", "Hóa đơn cần thanh toán", "Ngày đến hạn", "Tổng tài sản hôm nay"]
        for (expected, lines) in visionPages {
            for _ in 0..<20 {
                let page = lines.map { row -> Line in
                    guard let label = labels.first(where: { row.text.contains($0) }) else { return row }
                    var characters = Array(label.filter { $0 != " " || pick(2) == 0 })
                    let letters = characters.indices.filter { characters[$0].isLetter }
                    characters[letters[pick(letters.count)]] = "x"
                    return Line(text: row.text.replacingOccurrences(of: label, with: String(characters)), box: row.box)
                }
                XCTAssertEqual(ScreenReading.read(page), expected)
            }
        }
    }

    func testSummaryFieldsFailIndependently() {
        let noBill = ScreenReading.debt(owed: 7_500_000, limit: 20_000_000, toPay: nil, due: date(11, 1, 2027))
        let noDate = ScreenReading.debt(owed: 7_500_000, limit: 20_000_000, toPay: 1_250_000, due: nil)
        XCTAssertEqual(ScreenReading.read(Array(summary.prefix(3))), .debt(owed: 7_500_000, limit: 20_000_000, toPay: nil, due: nil))
        for text in ["8.000.000", "1.25.000", "1,250.000", "7 1.250.000", "₫1.25O.000"] {
            var bad = summary
            bad[4] = line(text, 0.37)
            XCTAssertEqual(ScreenReading.read(bad), noBill)
        }
        for text in ["Hóa đơn của tôi", "Hóa đơn đã thanh toán"] {
            var page = summary
            page[3] = line(text, 0.32)
            XCTAssertEqual(ScreenReading.read(page), noBill)
            XCTAssertFalse(page[3].isDebtLabel)
        }
        var bad = summary
        bad[5] = line("Ngày đến hạn 31 tháng 02 2027", 0.45)
        XCTAssertEqual(ScreenReading.read(bad), noDate)
        XCTAssertEqual(ScreenReading.read(summary + [line("12 tháng 01 2027", 0.49)]), noDate)
        XCTAssertEqual(ScreenReading.read(summary + [line("900.000", 0.41)]), noBill)
        XCTAssertEqual(ScreenReading.read(summary + [line("Hóa đơn cầ thanh toán", 0.34)]), noBill)
        XCTAssertEqual(ScreenReading.read(summary + [line("Ngày đế hạn", 0.48)]), noDate)
    }

    func testLabelBoundariesAndUncertainRequiredAmounts() {
        for icon in ["1", "(i)", "•", "©", "[?]"] {
            var page = summary
            page[2] = line("\(icon)Tổng hạn mứ20.000.000›", 0.23)
            page[5] = line("\(icon)Ngàyđến hạ11 tháng 01 2027", 0.45)
            XCTAssertTrue(page[2].isDebtLabel)
            XCTAssertEqual(ScreenReading.read(page), .debt(owed: 7_500_000, limit: 20_000_000,
                                                           toPay: 1_250_000, due: date(11, 1, 2027)))
        }
        for text in ["Tổng hạn mức₫20.000.000", "Tổng hạn mứcVND20.000.000", "Tổng hạn mức:20.000.000|"] {
            XCTAssertEqual(ScreenReading.read([summary[0], summary[1], line(text, 0.23)]),
                           .debt(owed: 7_500_000, limit: 20_000_000, toPay: nil, due: nil))
        }
        XCTAssertNil(ScreenReading.read([line("Số dư khả dụng 0", 0.1), line("Tổng hạn mức 0", 0.2)]))
        XCTAssertTrue(line("© Giao dịchthành côn", 0.1).isReceiptTitle)
        XCTAssertFalse(line("Giao dịch thành côngxyz", 0.1).isReceiptTitle)
        for text in ["Số dư hiện tại", "Số dư khả dụngxyz", "Số dư khá dụ"] {
            var page = summary
            page[0] = line(text, 0.1)
            XCTAssertNil(ScreenReading.read(page))
        }
        for text in ["₫12.5O0.000", "₫12.500.000 1", "₫12.500.000>>", "₫12.500.000%"] {
            var page = summary
            page[1] = line(text, 0.15)
            XCTAssertNil(ScreenReading.read(page))
        }
        XCTAssertNil(ScreenReading.read(summary + [line("Sốdư khả dụn", 0.11)]))
        XCTAssertNil(ScreenReading.read(summary + [line("Tổng hạn mứ", 0.24)]))
        XCTAssertNil(ScreenReading.read(summary + [line("1.000", 0.19)]))
        for (index, text) in [(3, "Tưx"), (5, "Tô")] {
            var page = receipt
            page[index] = line(text, page[index].box.minY)
            XCTAssertNil(ScreenReading.read(page))
        }
    }

    func testSummaryWithButtonsAndInfoIcon() {
        var lines = [
            pixels("SPAY PAGE", 366, 170, 556, 206),
            pixels("Số dư khả dụng", 50, 280, 286, 312),
            pixels("đ12.500.000", 46, 346, 474, 410),
            pixels("Quét mã", 710, 364, 840, 396),
            pixels("Tổng hạn mức 20.000.000 >", 50, 440, 482, 472),
            pixels("Hóa đơn cần thanh toán", 60, 538, 372, 566),
            pixels("đ1.250.000", 60, 588, 308, 630),
            pixels("Thanh toán ngay", 566, 600, 820, 630),
            pixels("ⓘ Ngày đến hạn 11 tháng 01 2027", 60, 660, 522, 690),
            pixels("Còn 16 ngày nữa hóa đơn sẽ quá hạn", 122, 752, 690, 784),
            pixels("Ghi chú về hóa đơn và ngày thanh toán", 122, 800, 836, 864),
            pixels("Hóa đơn của tôi", 148, 970, 388, 1000),
            pixels("Giao dịch", 604, 970, 746, 1000),
            pixels("Hạn mức lên đến 100tr", 80, 1280, 524, 1310)
        ]
        let expected = ScreenReading.debt(owed: 7_500_000, limit: 20_000_000, toPay: 1_250_000, due: date(11, 1, 2027))
        check(lines, expected)
        requireEach([1, 2, 4], in: lines)
        lines[4] = pixels("Tổng hạn mức", 50, 440, 240, 472)
        lines.append(pixels("20.000.000 >", 255, 440, 482, 472))
        for icon in ["i", "©", "ⓘ", "O", "(i)"] {
            lines[8] = pixels("\(icon) Ngày đến hạn 11 tháng 01 2027", 60, 660, 522, 690)
            XCTAssertEqual(ScreenReading.read(lines), expected)
        }
        requireEach([4, lines.count - 1], in: lines)
        for prefix in ["Trước", "i O", "123", "Quảng cáo"] {
            lines[8] = pixels("\(prefix) Ngày đến hạn 11 tháng 01 2027", 60, 660, 522, 690)
            XCTAssertEqual(ScreenReading.read(lines), .debt(owed: 7_500_000, limit: 20_000_000, toPay: 1_250_000, due: nil))
        }
    }

    func testCardCropWithNeighborAndAdverts() {
        func box(_ text: String, _ x: CGFloat, _ y: CGFloat, _ right: CGFloat, _ bottom: CGFloat) -> Line {
            pixels(text, x, y, right, bottom, width: 623, height: 1217)
        }
        let lines = [
            box("Thẻ mẫu", 76, 212, 438, 242), box("•••• ••••", 76, 250, 276, 272),
            box("Số dư hiện tại", 76, 322, 210, 340), box("VND 894,000", 76, 344, 200, 366),
            box("Hạn mức khả dụng:", 76, 372, 216, 388), box("VND 35,000,000", 76, 392, 196, 408),
            box("Thanh toán đến hạn", 306, 322, 462, 340), box("VND 0", 306, 344, 366, 366),
            box("25 Dec 2026", 306, 372, 392, 388), box("5", 567, 344, 580, 366),
            box("S", 567, 322, 578, 340), box("V", 567, 372, 582, 388),
            box("Thanh toán", 142, 504, 224, 522), box("Thanh toán bằng Điểm Thưởng", 308, 504, 530, 522),
            box("7.500.000 VND", 76, 606, 236, 624), box("700.000 VND", 306, 606, 450, 624)
        ]
        check(lines, .debt(owed: 894_000, limit: nil, toPay: 0, due: date(25, 12, 2026)))
        requireEach(Array(2...8), in: lines)
    }

    /// Text and boxes exactly as Vision returned them on the Mac for the drawn sample screens.
    func testTextAsReadOnTheMac() {
        func read(_ text: String, _ x: CGFloat, _ y: CGFloat, _ right: CGFloat, _ bottom: CGFloat) -> Line {
            pixels(text, x, y, right, bottom, width: 1000, height: 1000)
        }
        check([
            read("Số dư khả dụng", 53, 142, 288, 158),
            read("đ12.500.000", 45, 178, 412, 205),
            read("Tổng hạn mức 20.000.000 >", 53, 220, 466, 239),
            read("Hóa đơn cần thanh toán", 66, 268, 379, 284),
            read("₫1.250.000", 62, 299, 304, 320),
            read("• Ngày đến hạn 11 tháng 01 2027", 66, 330, 554, 347),
            read("Còn 16 ngày nữa hóa đơn sẽ quá hạn", 133, 378, 641, 393),
            read("Quét mã", 770, 184, 891, 197),
            read("Thanh toán ngay", 611, 301, 838, 317),
            read("Hạn mức lên đến 100tr", 87, 640, 433, 658),
        ], .debt(owed: 7_500_000, limit: 20_000_000, toPay: 1_250_000, due: date(11, 1, 2027)))
        check([
            read("Thẻ mẫu", 120, 176, 275, 198),
            read("........", 120, 211, 241, 221),
            read("Số dư hiện tại", 116, 264, 291, 283),
            read("VND 894,000", 120, 283, 304, 303),
            read("Hạn mức khả dụng:", 120, 305, 342, 322),
            read("VND 35,000,000", 120, 321, 316, 336),
            read("Thanh toán", 229, 415, 366, 428),
            read("7.500.000 VND", 116, 498, 333, 516),
            read("Thanh toán đến hạn", 491, 262, 729, 281),
            read("VND O", 487, 283, 583, 302),
            read("25 Dec 2026", 483, 304, 641, 322),
            read("Thanh toán bằng Điểm Thường", 491, 413, 837, 430),
            read("700.000 VND", 483, 498, 674, 516),
        ], .debt(owed: 894_000, limit: nil, toPay: 0, due: date(25, 12, 2026)))
        check([
            read("11:05", 111, 28, 213, 46),
            read("Giao dịch thành công", 24, 139, 424, 161),
            read("50.000", 33, 190, 291, 224),
            read("Không tính vào chi tiêu", 91, 247, 392, 263),
            read("11:05 - 26/12/2026 - Mã giao dịch: #100000000001 >", 29, 280, 787, 295),
            read("Chia sẻ", 779, 142, 874, 153),
            read("Từ", 66, 335, 104, 347),
            read("mo mo", 74, 366, 154, 376),
            read("Nguyễn Văn A", 145, 359, 375, 381),
            read("\"NGUYEN VAN A chuyen tien qua MoMo\"", 174, 391, 720, 405),
            read("Tới", 62, 428, 108, 443),
            read("NGUYEN VAN A", 170, 456, 408, 472),
            read("Techcombank - 1900000000000", 174, 483, 633, 495),
            read("Lưu người nhận để tìm lại nhanh hơn", 83, 541, 562, 556),
            read("Lưu", 829, 543, 887, 554),
        ], .payment(amount: 50_000, date: date(26, 12, 2026, 11, 5), reference: "100000000001",
                    receiver: "NGUYEN VAN A", bank: BankSource.techcombank.profile.name))
    }

    func testLetterOIsZeroOnlyNextToTheCurrency() {
        func bill(_ text: String) -> ScreenReading? {
            ScreenReading.read(columns.map { $0.text == "VND 0" ? Line(text: text, box: $0.box) : $0 })
        }
        let due = date(25, 12, 2026)
        XCTAssertEqual(bill("VND O"), .debt(owed: 894_000, limit: nil, toPay: 0, due: due))
        XCTAssertEqual(bill("VND 12,OOO"), .debt(owed: 894_000, limit: nil, toPay: 12_000, due: due))
        XCTAssertNil(bill("O"))
    }

    func testReceiptWithShareActionAndIndentedBlocks() {
        let bank = BankSource.techcombank.profile.name
        let account = pixels("\(bank) - 1900000000000", 162, 962, 632, 990)
        var lines = [
            pixels("11:05", 108, 52, 205, 86),
            pixels("Giao dịch thành công", 27, 272, 492, 312), pixels("Chia sẻ", 720, 280, 830, 306),
            pixels("50.000", 30, 362, 366, 434), pixels("đ", 380, 388, 418, 430),
            pixels("Không tính vào chi tiêu", 84, 492, 400, 520),
            pixels("11:05 - 26/12/2026 - Mã giao dịch: #100000000001 >", 26, 558, 790, 588),
            pixels("Từ", 62, 668, 96, 694), pixels("mo mo", 70, 730, 120, 772),
            pixels("Nguyễn Văn A", 162, 722, 418, 752),
            pixels("“NGUYEN VAN A chuyen tien qua MoMo”", 162, 778, 754, 806),
            pixels("Tới", 62, 856, 100, 884), pixels("NGUYEN VAN A", 162, 910, 448, 940), account,
            pixels("Lưu người nhận để tìm lại nhanh hơn", 80, 1080, 584, 1108), pixels("Lưu", 766, 1080, 824, 1108),
            pixels("Kiểm tra thông tin trước khi chuyển tiền cho người nhận.", 42, 1196, 702, 1258),
            pixels("Chuyển thêm", 126, 1330, 354, 1360), pixels("Chia tiền", 604, 1330, 756, 1360),
            pixels("100.000 đ", 42, 1530, 244, 1570)
        ]
        check(lines, .payment(amount: 50_000, date: date(26, 12, 2026, 11, 5), reference: "100000000001",
                              receiver: "NGUYEN VAN A", bank: bank))
        requireEach([1, 3, 6, 7, 11, 12], in: lines)
        XCTAssertNil(ScreenReading.read(lines + [pixels("1.000 đ", 54, 526, 210, 552)]))
        var withoutReceiver = lines
        withoutReceiver.removeSubrange(12...13)
        XCTAssertNil(ScreenReading.read(withoutReceiver))
        lines[10] = pixels(account.text, 162, 778, 754, 806)
        lines.remove(at: 13)
        lines.remove(at: 8)
        XCTAssertNil(ScreenReading.read(lines))
        lines[9] = pixels("\(bank) - ••••", 162, 778, 754, 806)
        XCTAssertNil(ScreenReading.read(lines))
    }

    func testAvailableAndLimit() {
        let expected = ScreenReading.debt(owed: 7_500_000, limit: 20_000_000, toPay: 1_250_000, due: date(11, 1, 2027))
        check(summary, expected)
        var split = summary
        split[1] = line("12,500,000", 0.15)
        split.append(line("₫", 0.15, 0.07, 0.025))
        split[2] = line("Tong han muc", 0.23)
        split.append(line("20.000.000 >", 0.23, 0.58))
        split[4] = line("D1.250.000", 0.37)
        check(split, expected)
    }

    func testIndependentColumnsAndClippedEdges() {
        check(columns, .debt(owed: 894_000, limit: nil, toPay: 0, due: date(25, 12, 2026)))
        var edited = columns
        edited[5] = line("400,000 VND", 0.27, 0.55)
        check(edited, .debt(owed: 894_000, limit: nil, toPay: 400_000, due: date(25, 12, 2026)))
    }

    func testReceiverOnlyAndBankWithoutAccount() {
        let time = date(26, 12, 2026, 11, 5)
        check(receipt, .payment(amount: 50_000, date: time, reference: "100000000001", receiver: "Quầy mẫu", bank: nil))
        var plain = receipt
        plain[0] = line("Giao dich thanh cong", 0.1)
        plain[1] = line("50000", 0.16)
        plain.append(line("d", 0.195))
        plain[2] = line("11:05 - 26/12/2026 - Ma giao dich: #100000000001", 0.23)
        plain[3] = line("Tu", 0.32)
        plain[5] = line("Toi", 0.49)
        check(plain, .payment(amount: 50_000, date: time, reference: "100000000001", receiver: "Quầy mẫu", bank: nil))
        var inline = receipt
        inline.removeLast()
        inline[5] = line("Toi: Quầy mẫu", 0.49)
        check(inline, .payment(amount: 50_000, date: time, reference: "100000000001", receiver: "Quầy mẫu", bank: nil))
        var transfer = receipt
        transfer[0] = line("Giao dich thanh cong", 0.1)
        transfer.append(line("Ngân hàng mẫu - 0000000000000", 0.59))
        check(transfer, .payment(amount: 50_000, date: time, reference: "100000000001",
                                 receiver: "Quầy mẫu", bank: "Ngân hàng mẫu"))
    }

    func testContradictionsMalformedNumbersAndAmbiguityStopTheWholeReading() {
        for (input, index, text) in [(summary, 1, "đ21.000.000"), (summary, 1, "812.500.000"),
                                    (columns, 5, "VND 900,000"), (columns, 1, "VND -894,000"),
                                    (columns, 6, "31 Apr 2026"), (receipt, 1, "0 đ"),
                                    (receipt, 2, "24:30 - 31/02/2026 - Mã giao dịch: #100000000001")] {
            var bad = input
            bad[index] = Line(text: text, box: input[index].box)
            XCTAssertNil(ScreenReading.read(bad))
        }
        XCTAssertNil(ScreenReading.read(summary + [line("5", 0.15, 0.07, 0.025)]))
        XCTAssertNil(ScreenReading.read(summary + [line("Tổng hạn mức 21.000.000", 0.28)]))
        XCTAssertNil(ScreenReading.read(columns + [line("VND 123,000", 0.28, 0.55)]))
        XCTAssertNil(ScreenReading.read(receipt + [line("8.000 đ", 0.2)]))
        XCTAssertNil(ScreenReading.read(Array(receipt.dropLast())))
        XCTAssertNil(ScreenReading.read([line("VND 100,000", 0.4)]))
    }
}
