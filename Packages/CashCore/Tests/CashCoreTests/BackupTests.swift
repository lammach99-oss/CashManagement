import Foundation
import XCTest
@testable import CashCore

final class BackupTests: XCTestCase {
    func testHeaderAndLimits() throws {
        let salt = Data(0..<16)
        let header = try XCTUnwrap(BackupHeader(build: 5, salt: salt, originalBytes: 4096))
        let data = header.data
        XCTAssertEqual(data.count, 33)
        XCTAssertEqual(Array(data.prefix(9)), [83, 71, 68, 66, 1, 0, 0, 0, 5])
        XCTAssertEqual(Array(data.suffix(8)), [0, 9, 39, 192, 0, 0, 16, 0])
        XCTAssertEqual(BackupHeader(data: data), header)
        XCTAssertNil(BackupHeader(data: data.dropLast()))
        for index in [0, 4, 25, 29] {
            var changed = data
            changed[index] = 255
            XCTAssertNil(BackupHeader(data: changed))
        }
        XCTAssertNil(BackupHeader(build: 5, salt: Data(), originalBytes: 4096))
        XCTAssertNil(BackupHeader(build: 5, salt: salt, originalBytes: Int.max))
        XCTAssertNil(BackupHeader(build: 5, salt: salt, originalBytes: 0))
        XCTAssertNil(BackupHeader.partCount(bytes: 61))
        XCTAssertNil(BackupHeader.partCount(bytes: Int.max))
        XCTAssertNil(BackupHeader.partCount(bytes: -1))
        XCTAssertNotNil(BackupHeader.partCount(bytes: BackupHeader.maxBytes))
        XCTAssertNil(BackupHeader.partCount(bytes: BackupHeader.maxBytes + 1))
    }

    func testBase64Parts() throws {
        for size in [33749, 33750, 33751, 67501] {
            let data = Data(repeating: 255, count: size)
            let parts = try XCTUnwrap(BackupHeader.parts(data))
            XCTAssertEqual(parts.count, size <= 33750 ? 1 : size <= 67500 ? 2 : 3)
            XCTAssertTrue(parts.dropLast().allSatisfy { $0.utf8.count == 45000 })
            XCTAssertTrue(parts.allSatisfy { $0.utf8.count <= 45000 })
            XCTAssertEqual(Data(base64Encoded: parts.joined()), data)
        }
    }

    func testDailyNeedsChangesAndNewCalendarDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 86401)
        func due(_ last: Date?, _ changed: Bool) -> Bool {
            BackupSchedule.due(last: last, changed: changed, now: now, calendar: calendar)
        }
        XCTAssertTrue(due(nil, true))
        XCTAssertFalse(due(nil, false))
        XCTAssertFalse(due(now.addingTimeInterval(-2), false))
        XCTAssertTrue(due(now.addingTimeInterval(-2), true))
        XCTAssertFalse(due(now.addingTimeInterval(-1), true))
        XCTAssertFalse(due(now.addingTimeInterval(90000), true))
    }

    func testLockUsesElapsedBackgroundTime() {
        XCTAssertFalse(LockTiming.expired(after: .milliseconds(59999)))
        XCTAssertTrue(LockTiming.expired(after: .seconds(60)))
        XCTAssertTrue(LockTiming.expired(after: .seconds(600)))
    }
}
