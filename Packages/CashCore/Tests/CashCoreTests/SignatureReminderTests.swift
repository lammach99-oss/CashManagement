import CashCore
import Foundation
import XCTest

final class SignatureReminderTests: XCTestCase {
    private let expiration = Date(timeIntervalSince1970: 1_735_689_600)

    private func profile(_ fields: String) -> Data {
        let xml = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>\(fields)</dict></plist>"
        return Data([0x30, 0x82, 0xff]) + Data(xml.utf8) + Data([0xfe, 0x00])
    }

    func testReadsDateInsideBinaryEnvelope() {
        let bytes = profile("<key>ExpirationDate</key><date>2025-01-01T00:00:00Z</date>")
        XCTAssertEqual(SignatureReminder.expiration(in: bytes), expiration)
    }

    func testMissingOrUnreadableDate() {
        for bytes in [Data(), Data([0xff, 0x00]), profile(""),
                      profile("<key>ExpirationDate</key><string>bad</string>"),
                      Data("<plist><dict><key>ExpirationDate</key><date>2025-01-01T00:00:00Z</date></dict>".utf8)] {
            XCTAssertNil(SignatureReminder.expiration(in: bytes))
        }
    }

    func testOnlyFutureAlertsRemain() {
        let day = expiration.addingTimeInterval(-86_400)
        let hours = expiration.addingTimeInterval(-10_800)
        func dates(_ now: Date) -> [Date] {
            SignatureReminder.schedule(expiration: expiration, now: now).map(\.fireDate)
        }
        XCTAssertEqual(dates(day.addingTimeInterval(-1)), [day, hours])
        XCTAssertEqual(dates(day), [hours])
        XCTAssertTrue(dates(hours).isEmpty)
        XCTAssertTrue(dates(expiration.addingTimeInterval(1)).isEmpty)
    }
}
