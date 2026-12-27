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
        requireEach([1, 2, 4, 5, 6, 8], in: lines)
        lines[4] = pixels("Tổng hạn mức", 50, 440, 240, 472)
        lines.append(pixels("20.000.000 >", 255, 440, 482, 472))
        for icon in ["i", "©", "ⓘ", "O", "(i)"] {
            lines[8] = pixels("\(icon) Ngày đến hạn 11 tháng 01 2027", 60, 660, 522, 690)
            XCTAssertEqual(ScreenReading.read(lines), expected)
        }
        requireEach([4, lines.count - 1], in: lines)
        for prefix in ["Trước", "i O", "123", "Quảng cáo"] {
            lines[8] = pixels("\(prefix) Ngày đến hạn 11 tháng 01 2027", 60, 660, 522, 690)
            XCTAssertNil(ScreenReading.read(lines))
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
                                    (summary, 4, "8.000.000"), (summary, 4, "1.25.000"),
                                    (summary, 4, "1,250.000"), (summary, 4, "7 1.250.000"),
                                    (summary, 5, "Ngày đến hạn 31 tháng 02 2027"),
                                    (columns, 5, "VND 900,000"), (columns, 1, "VND -894,000"),
                                    (columns, 6, "31 Apr 2026"), (receipt, 1, "0 đ"),
                                    (receipt, 2, "24:30 - 31/02/2026 - Mã giao dịch: #100000000001")] {
            var bad = input
            bad[index] = Line(text: text, box: input[index].box)
            XCTAssertNil(ScreenReading.read(bad))
        }
        XCTAssertNil(ScreenReading.read(summary + [line("12 tháng 01 2027", 0.49)]))
        XCTAssertNil(ScreenReading.read(summary + [line("5", 0.15, 0.07, 0.025)]))
        XCTAssertNil(ScreenReading.read(summary + [line("900.000", 0.41)]))
        XCTAssertNil(ScreenReading.read(summary + [line("Tổng hạn mức 21.000.000", 0.28)]))
        XCTAssertNil(ScreenReading.read(columns + [line("VND 123,000", 0.28, 0.55)]))
        XCTAssertNil(ScreenReading.read(receipt + [line("8.000 đ", 0.2)]))
        XCTAssertNil(ScreenReading.read(Array(receipt.dropLast())))
        XCTAssertNil(ScreenReading.read([line("VND 100,000", 0.4)]))
    }
}
