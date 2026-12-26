import CashCore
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
