import Foundation
import XCTest
@testable import CashCore

final class RestoreTests: XCTestCase {
    private let input = BankNotice(source: .techcombank, title: "+1.000 VND", subtitle: "TK",
                                   body: "mua hàng", receivedAt: Date(timeIntervalSince1970: 123))

    func testReplayAcknowledgesOnlySavedRowsAndReusesIDAfterCrash() throws {
        var queue = RestoreInbox()
        try queue.append(input)
        try queue.append(input)
        var disk = try queue.encoded()
        var saved = Set<String>()
        enum Failure: Error { case crash }
        XCTAssertThrowsError(try queue.replay(record: { id, notice in
            XCTAssertEqual(notice.receivedAt, self.input.receivedAt)
            saved.insert(id)
        }, persist: { _ in throw Failure.crash }))
        queue = try RestoreInbox(data: disk)
        XCTAssertThrowsError(try queue.replay(record: { id, _ in
            if !saved.contains(id) { throw Failure.crash }
        }, persist: { disk = $0 }))
        queue = try RestoreInbox(data: disk)
        try queue.replay(record: { id, notice in
            XCTAssertEqual(notice.body, "mua hàng")
            XCTAssertTrue(saved.insert(id).inserted)
        }, persist: { disk = $0 })
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(try RestoreInbox(data: disk).isEmpty)
    }

    func testInboxDoesNotEvictOnOverflowOrDecodeDamage() throws {
        var queue = RestoreInbox()
        for _ in 0..<RestoreInbox.capacity { try queue.append(input) }
        let full = try queue.encoded()
        XCTAssertThrowsError(try queue.append(input))
        XCTAssertEqual(try queue.encoded(), full)
        XCTAssertThrowsError(try RestoreInbox(data: Data("broken".utf8)))
        var empty = RestoreInbox()
        XCTAssertThrowsError(try empty.append(BankNotice(source: .momo, title: "", subtitle: "",
            body: String(repeating: "x", count: RestoreInbox.byteLimit), receivedAt: Date())))
        XCTAssertTrue(empty.isEmpty)
    }

    func testRestoreBlocksThroughReopenAndOnlyFreshInstallCanCreate() {
        XCTAssertFalse(RestoreState.idle.blocksWrites)
        XCTAssertTrue(RestoreState.preparing.blocksWrites)
        XCTAssertTrue(RestoreState.staged.blocksWrites)
        XCTAssertTrue(RestoreState.canCreate(hadStore: false, previous: false, staged: false))
        XCTAssertFalse(RestoreState.canCreate(hadStore: true, previous: false, staged: false))
        XCTAssertFalse(RestoreState.canCreate(hadStore: false, previous: true, staged: false))
        XCTAssertFalse(RestoreState.canCreate(hadStore: false, previous: false, staged: true))
    }

    func testEmptyStoreProbesUnlessThisConnectionStartedFreshHere() {
        let id = UUID()
        XCTAssertTrue(SheetRestore.shouldProbe(hasLocalData: false, freshID: nil, localID: nil))
        XCTAssertTrue(SheetRestore.shouldProbe(hasLocalData: false, freshID: id, localID: nil))
        XCTAssertTrue(SheetRestore.shouldProbe(hasLocalData: false, freshID: nil, localID: id))
        XCTAssertTrue(SheetRestore.shouldProbe(hasLocalData: false, freshID: id, localID: UUID()))
        XCTAssertFalse(SheetRestore.shouldProbe(hasLocalData: false, freshID: id, localID: id))
        XCTAssertFalse(SheetRestore.shouldProbe(hasLocalData: true, freshID: nil, localID: nil))
    }

    func testRemoteDataOrBackupsRequireAChoice() {
        XCTAssertFalse(SheetRestore.shouldWait(hasBackups: false, hasData: false))
        XCTAssertTrue(SheetRestore.shouldWait(hasBackups: false, hasData: true))
        XCTAssertTrue(SheetRestore.shouldWait(hasBackups: true, hasData: false))
        XCTAssertTrue(SheetRestore.shouldWait(hasBackups: true, hasData: true))
    }

    func testReadOnlyConnectionRequiresMatchingCompletedRestore() {
        let id = UUID()
        XCTAssertTrue(SheetRestore.waiting(id, completed: nil))
        XCTAssertTrue(SheetRestore.waiting(id, completed: UUID()))
        XCTAssertFalse(SheetRestore.waiting(id, completed: id))
        XCTAssertFalse(SheetRestore.waiting(nil, completed: nil))
    }

    func testFirstBackupDueEvenWhenBothRevisionsAreAbsentOrEqual() {
        let now = Date()
        XCTAssertTrue(BackupSchedule.due(last: nil, revision: nil, uploaded: nil, now: now, calendar: .current))
        XCTAssertTrue(BackupSchedule.due(last: nil, revision: "x", uploaded: "x", now: now, calendar: .current))
        XCTAssertFalse(BackupSchedule.due(last: now, revision: "y", uploaded: "x", now: now, calendar: .current))
    }

    func testSceneChoicePrefersActiveAndDropsDisconnected() {
        XCTAssertEqual(CoverScene.preferred([.background, .inactive, .active]), 2)
        XCTAssertEqual(CoverScene.preferred([.background, .inactive]), 1)
        XCTAssertEqual(CoverScene.preferred([.active, .active], current: 1), 1)
        XCTAssertEqual(CoverScene.preferred([.disconnected, .background], current: 0), 1)
        XCTAssertNil(CoverScene.preferred([.disconnected]))
        XCTAssertNil(CoverScene.preferred([]))
    }

    func testBankTextMasksGroupedAndPlainAmountsButLeavesTypedMemos() {
        let text = "Mã GD 123456, trả 1.234.500đ, còn 20 000 VND, +12,50 USD"
        XCTAssertEqual(NoticePrivacy.text(text, hidden: true, typed: false),
                       "Mã GD •••, trả •••đ, còn ••• VND, +••• USD")
        XCTAssertEqual(NoticePrivacy.text(text, hidden: true, typed: true), text)
        XCTAssertEqual(NoticePrivacy.text(text, hidden: false, typed: false), text)
        XCTAssertEqual(NoticePrivacy.text(text, hidden: true, typed: false, understood: false),
                       "Thông báo chưa đọc được")
        XCTAssertEqual(NoticePrivacy.text("SD 1\u{202f}000\u{00a0}500,00", hidden: true, typed: false), "SD •••")
    }

    func testListSkipsBadRowsAndDuplicateIDs() throws {
        let id = UUID().uuidString
        let other = UUID().uuidString
        func row(_ key: String, _ bytes: Int, _ date: Int, _ version: String = "1.4") -> String {
            #"{"id":"\#(key)","bytes":\#(bytes),"date":\#(date),"appVersion":"\#(version)"}"#
        }
        let rows = [row(id, 62, 1000), "null", "{}", row("bad", 100, 500),
                    row(other, 61, 100), row(other, 100, -1), row(other, 100, 100_000_000_000_000),
                    row(other, 100, 1234, "x"), row(id, 62, 999), row(other, 100, 2000)]
        let list = try JSONDecoder().decode(BackupCopies.self, from: Data("[\(rows.joined(separator: ","))]".utf8))
        XCTAssertEqual(list.copies.map(\.id), [other, id])
        XCTAssertEqual(list.copies.last?.date, Date(timeIntervalSince1970: 1))
        XCTAssertTrue(list.hasEntries)
        let damaged = try JSONDecoder().decode(BackupCopies.self, from: Data("[null]".utf8))
        XCTAssertTrue(damaged.hasEntries)
        XCTAssertTrue(damaged.copies.isEmpty)
    }
}
