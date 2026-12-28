import CashCore
import XCTest

final class SyncTransferTests: XCTestCase {
    private func change(_ kind: SyncKind, _ id: String) -> SyncChange {
        .upsert(SyncRecord(kind: kind, id: id, fields: [:]))
    }

    func testUploadOrdersByKindThenIDAcrossCalls() throws {
        let order: [SyncKind] = [.category, .asset, .credit, .rule, .budget, .recurring, .gold,
                                 .notice, .gap, .day, .summary, .assetCapital, .assetChange]
        let expected = order.flatMap { kind in
            [SyncChange.delete(SyncKey(kind: kind, id: "a")), change(kind, "b")]
        }
        var measured: [SyncChange] = []
        let batches = try SyncUpload.batches(Array(expected.reversed())) { change in
            measured.append(change)
            return 45_000
        }
        XCTAssertEqual(batches.map(\.count), [15, 11])
        XCTAssertEqual(batches.flatMap { $0 }, expected)
        XCTAssertEqual(measured, expected)
    }

    func testBatchLimitsExactFitAndSingleMeasurement() throws {
        let rows = (0...1000).map { change(.asset, String($0)) }
        var calls = 0
        let batches = try SyncUpload.batches(rows) { _ in
            calls += 1
            return 700
        }
        XCTAssertEqual(calls, 1001)
        XCTAssertEqual(batches.map(\.count), [1000, 1])
        XCTAssertEqual(batches.first?.first, rows.first)
        XCTAssertEqual(try SyncUpload.batches(rows) { _ in 1 }.map(\.count), [1000, 1])
        XCTAssertEqual(try SyncUpload.batches(Array(rows.prefix(21))) { _ in 35_000 }.map(\.count), [20, 1])
        XCTAssertTrue(try SyncUpload.batches([]) { _ in 1 }.isEmpty)
        XCTAssertThrowsError(try SyncUpload.batches([rows[0]]) { _ in 45_001 }) {
            XCTAssertEqual($0 as? SyncError, .tooLarge(SyncKey(kind: .asset, id: "0")))
        }
        XCTAssertThrowsError(try SyncUpload.batches([rows[0], .delete(rows[0].key)]) { _ in 5 })
        XCTAssertThrowsError(try SyncUpload.batches([rows[0]]) { _ in 0 })
        XCTAssertThrowsError(try SyncUpload.batches([rows[0]]) { _ in throw SyncError.invalidRecord })
    }

    func testPullAcceptsConsecutivePagesWithGrowingHead() throws {
        var pull = SyncPull(after: 2)
        try pull.accept(head: 6, more: true, sequences: [3, 4])
        XCTAssertEqual(pull.cursor, 4)
        XCTAssertFalse(pull.finished)
        XCTAssertThrowsError(try pull.accept(head: 5, more: false, sequences: [5]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, sequences: [6]))
        XCTAssertEqual(pull.cursor, 4)
        try pull.accept(head: 7, more: false, sequences: [5, 6, 7])
        XCTAssertTrue(pull.finished)
        XCTAssertEqual(pull.cursor, 7)
        XCTAssertThrowsError(try pull.accept(head: 7, more: false, sequences: []))
        var quiet = SyncPull(after: 7)
        try quiet.accept(head: 7, more: false, sequences: [])
        XCTAssertTrue(quiet.finished)
    }

    func testInvalidPullCannotAdvanceCursor() throws {
        var pull = SyncPull(after: 4)
        XCTAssertThrowsError(try pull.accept(head: 3, more: false, sequences: []))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, sequences: []))
        XCTAssertThrowsError(try pull.accept(head: 6, more: true, sequences: []))
        XCTAssertThrowsError(try pull.accept(head: 6, more: true, sequences: [5, 6]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, sequences: [5]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, sequences: [4, 5, 6]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, sequences: [5, 5, 6]))
        XCTAssertThrowsError(try pull.accept(head: 7, more: false, sequences: [5, 7]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, sequences: [5, 6, 7]))
        XCTAssertEqual(pull.cursor, 4)
        XCTAssertFalse(pull.finished)
        try pull.accept(head: 6, more: false, sequences: [5, 6])
        var negative = SyncPull(after: -1)
        XCTAssertThrowsError(try negative.accept(head: 0, more: false, sequences: [0]))
    }

    func testPullStopsAtJournalLimit() throws {
        let limit = 100_000
        var pull = SyncPull(after: 0)
        try pull.accept(head: limit, more: true, sequences: Array(1..<limit))
        XCTAssertThrowsError(try pull.accept(head: limit + 1, more: true, sequences: [limit])) {
            XCTAssertEqual($0 as? SyncError, .pullLimit)
        }
        XCTAssertEqual(pull.cursor, limit - 1)
        try pull.accept(head: limit, more: false, sequences: [limit])
        XCTAssertTrue(pull.finished)
        var overflow = SyncPull(after: .max)
        XCTAssertThrowsError(try overflow.accept(head: .max, more: false, sequences: [.min]))
    }
}
