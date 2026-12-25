import CashCore
import XCTest

final class SyncTransferTests: XCTestCase {
    private func change(_ kind: SyncKind, _ id: String, _ fields: [String: SyncValue] = [:]) -> SyncChange {
        .upsert(SyncRecord(kind: kind, id: id, fields: fields))
    }

    func testEveryPrefixKeepsReferencesClosedEvenDuringReplacement() throws {
        let order: [SyncKind] = [.category, .asset, .credit, .rule, .budget, .recurring, .gold,
                                 .notice, .gap, .day, .summary]
        func family(_ id: String) -> [SyncChange] {
            let link = SyncValue.string(id)
            return [change(.category, id), change(.asset, id), change(.credit, id, ["spendingCategoryID": link]),
                    change(.rule, id, ["categoryID": link]), change(.budget, id, ["categoryID": link]),
                    change(.recurring, id, ["asset": link, "credit": link]), change(.gold, id),
                    change(.notice, id, ["card": link, "otherCard": link, "credit": link]),
                    change(.gap, id, ["entryID": link]), change(.day, id), change(.summary, id)]
        }
        let old = family("old")
        let input = old.map { SyncChange.delete($0.key) } + Array(family("new").reversed())
        let batches = try SyncUpload.batches(input) { _ in 45_000 }
        XCTAssertEqual(batches.map(\.count), [15, 7])
        let ordered = batches.flatMap { $0 }
        XCTAssertEqual(ordered.map(\.key.kind), order + Array(order.reversed()))
        var state = Dictionary(uniqueKeysWithValues: old.compactMap(\.record).map { ($0.key, $0) })
        let references: [String: SyncKind] = ["asset": .asset, "card": .asset, "otherCard": .asset,
                                              "credit": .credit, "categoryID": .category,
                                              "spendingCategoryID": .category, "entryID": .notice]
        for item in ordered {
            state[item.key] = item.record
            for record in state.values {
                for (field, kind) in references {
                    if case .string(let id)? = record.fields[field] {
                        XCTAssertNotNil(state[SyncKey(kind: kind, id: id)])
                    }
                }
            }
        }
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

    private let a = String(repeating: "a", count: 43)
    private let b = String(repeating: "b", count: 43)

    func testPullAllowsGapsGrowingHeadAndReplacedRowsButRejectsRewinding() throws {
        var pull = SyncPull(after: 2)
        try pull.accept(head: 8, more: true, rows: [(a, 5)])
        XCTAssertEqual(pull.cursor, 5)
        XCTAssertFalse(pull.finished)
        XCTAssertThrowsError(try pull.accept(head: 8, more: false, rows: [(b, 5)]))
        XCTAssertThrowsError(try pull.accept(head: 7, more: false, rows: [(b, 7)]))
        XCTAssertEqual(pull.cursor, 5)
        try pull.accept(head: 9, more: false, rows: [(b, 6), (a, 9)])
        XCTAssertTrue(pull.finished)
        XCTAssertEqual(pull.cursor, 9)
        XCTAssertThrowsError(try pull.accept(head: 9, more: false, rows: []))
        var quiet = SyncPull(after: 9)
        try quiet.accept(head: 9, more: false, rows: [])
        XCTAssertTrue(quiet.finished)
    }

    func testInvalidPullCannotAdvanceCursor() {
        var pull = SyncPull(after: 4)
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, rows: [("", 6)]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, rows: [(String(repeating: "+", count: 43), 6)]))
        XCTAssertThrowsError(try pull.accept(head: 3, more: false, rows: []))
        XCTAssertThrowsError(try pull.accept(head: 5, more: false, rows: []))
        XCTAssertThrowsError(try pull.accept(head: 6, more: true, rows: []))
        XCTAssertThrowsError(try pull.accept(head: 6, more: true, rows: [(a, 6)]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, rows: [(a, 5)]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: true, rows: [(a, 4)]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, rows: [(a, 7)]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, rows: [(a, 5), (a, 6)]))
        XCTAssertThrowsError(try pull.accept(head: 6, more: false, rows: [(a, 6), (b, 6)]))
        XCTAssertThrowsError(try pull.accept(head: 7, more: true, rows: [(a, 6), (b, 5)]))
        XCTAssertEqual(pull.cursor, 4)
    }

    func testPullTotalLimitSpansPages() throws {
        var pull = SyncPull(after: 0)
        let max = SyncPull.rowLimit
        try pull.accept(head: max + 1, more: true, rows: [(a, 1)])
        let rest = (2...(max + 1)).map { (String(repeating: "0", count: 43 - String($0).count) + String($0), $0) }
        XCTAssertThrowsError(try pull.accept(head: max + 1, more: false, rows: rest)) {
            XCTAssertEqual($0 as? SyncError, .pullLimit)
        }
        XCTAssertEqual(pull.cursor, 1)
    }
}
