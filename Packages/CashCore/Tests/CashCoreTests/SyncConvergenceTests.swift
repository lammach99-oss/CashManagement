import CashCore
import Foundation
import XCTest

final class SyncConvergenceTests: XCTestCase {
    private enum Failure: Error, Equatable { case stale, interrupted, lostReply }

    private struct Journal {
        struct Row {
            let sequence: Int
            let uploadID: UUID
            let change: SyncChange
        }

        private(set) var committed: [Row] = []
        private var staged: [Row] = []
        var head: Int { committed.count }
        var records: [SyncKey: SyncRecord] {
            committed.reduce(into: [:]) { state, row in
                state[row.change.key] = row.change.record
            }
        }

        mutating func push(_ batch: [SyncChange], after: Int, id: UUID, offset: Int, done: Bool) throws -> Int {
            guard head == after else { throw Failure.stale }
            if offset == 0 { staged.removeAll() }
            guard staged.count == offset, staged.allSatisfy({ $0.uploadID == id }) else { throw Failure.stale }
            for change in batch {
                staged.append(Row(sequence: head + staged.count + 1, uploadID: id, change: change))
            }
            if done {
                committed.append(contentsOf: staged)
                staged.removeAll()
            }
            return head
        }
    }

    private struct Device {
        var local: [SyncKey: SyncRecord] = [:]
        var base: [SyncKey: SyncRecord] = [:]
        var cursor = 0
        var pendingID: UUID?

        mutating func prepare(_ journal: Journal) throws -> [[SyncChange]] {
            var pull = SyncPull(after: cursor)
            var agreed = base
            var remote: [SyncChange] = []
            var rows = journal.committed.dropFirst(cursor)
            repeat {
                let page = rows.prefix(7)
                rows = rows.dropFirst(page.count)
                try pull.accept(head: journal.head, more: !rows.isEmpty, sequences: page.map(\.sequence))
                for row in page {
                    // A lost reply leaves our committed rows before any edits built on them.
                    if row.uploadID == pendingID {
                        agreed[row.change.key] = row.change.record
                    } else {
                        remote.append(row.change)
                    }
                }
            } while !pull.finished
            let plan = try SyncMerge(base: Array(agreed.values), local: Array(local.values),
                                     remote: SyncMerge.latest(remote))
            for change in plan.apply { local[change.key] = change.record }
            base = Dictionary(uniqueKeysWithValues: plan.base.map { ($0.key, $0) })
            cursor = pull.cursor
            pendingID = nil
            return try SyncUpload.batches(plan.upload) { _ in 44_000 }
        }

        mutating func send(_ batches: [[SyncChange]], to journal: inout Journal, failure: Failure? = nil) throws {
            guard !batches.isEmpty else { return }
            let id = UUID()
            pendingID = id
            var offset = 0
            var head = cursor
            for (index, batch) in batches.enumerated() {
                let done = index == batches.count - 1
                head = try journal.push(batch, after: cursor, id: id, offset: offset, done: done)
                offset += batch.count
                if !done && failure == .interrupted { throw Failure.interrupted }
            }
            if failure == .lostReply { throw Failure.lostReply }
            for change in batches.joined() { base[change.key] = change.record }
            cursor = head
            pendingID = nil
        }

        mutating func sync(_ journal: inout Journal) throws {
            let batches = try prepare(journal)
            try send(batches, to: &journal)
        }

        mutating func create(_ id: Int, kind: SyncKind) -> SyncKey {
            let record = SyncRecord(kind: kind, id: String(id), fields: ["amount": .integer(Int64(id))])
            local[record.key] = record
            return record.key
        }
    }

    func testInterruptedUploadIsInvisibleAndRetriesEveryRowAfterAnotherCommit() throws {
        var journal = Journal()
        var first = Device()
        var second = Device()
        for id in 0..<20 { _ = first.create(id, kind: .asset) }
        let batches = try first.prepare(journal)
        XCTAssertEqual(batches.map(\.count), [15, 5])
        XCTAssertThrowsError(try first.send(batches, to: &journal, failure: .interrupted)) {
            XCTAssertEqual($0 as? Failure, .interrupted)
        }
        XCTAssertEqual(journal.head, 0)
        XCTAssertEqual(first.cursor, 0)
        XCTAssertTrue(first.base.isEmpty)
        try second.sync(&journal)
        XCTAssertTrue(second.local.isEmpty)
        _ = second.create(20, kind: .notice)
        try second.sync(&journal)
        XCTAssertEqual(journal.head, 1)
        let retry = try first.prepare(journal)
        XCTAssertEqual(retry, batches)
        try first.send(retry, to: &journal)
        try second.sync(&journal)
        XCTAssertEqual(journal.head, 21)
        XCTAssertEqual(journal.records.count, 21)
        XCTAssertEqual(first.local, journal.records)
        XCTAssertEqual(second.local, first.local)
    }

    func testLostReplyMakesOurUploadTheBaseBeforeMergingLaterEdits() throws {
        var journal = Journal()
        var first = Device()
        var second = Device()
        for id in 0..<20 { _ = first.create(id, kind: .asset) }
        let batches = try first.prepare(journal)
        let edited = try XCTUnwrap(batches.last?.last?.key)
        XCTAssertThrowsError(try first.send(batches, to: &journal, failure: .lostReply)) {
            XCTAssertEqual($0 as? Failure, .lostReply)
        }
        XCTAssertEqual(journal.head, 20)
        XCTAssertEqual(first.cursor, 0)
        XCTAssertTrue(first.base.isEmpty)
        try second.sync(&journal)
        XCTAssertEqual(second.local.count, 20)
        second.local[edited]?.fields["amount"] = .integer(50)
        try second.sync(&journal)
        second.local[edited]?.fields["amount"] = .integer(60)
        try second.sync(&journal)

        XCTAssertTrue(try first.prepare(journal).isEmpty)
        XCTAssertEqual(first.local[edited]?.fields["amount"], .integer(60))
        XCTAssertEqual(first.cursor, 22)
        XCTAssertNil(first.pendingID)
        XCTAssertEqual(first.base, journal.records)
        XCTAssertEqual(first.local, second.local)
        XCTAssertEqual(first.local, journal.records)
    }

    private struct Generator {
        var state: UInt64 = 0x51_7A_2D
        mutating func pick(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 32) % UInt64(count))
        }
    }

    func testThreeDevicesConvergeAfterSeededOfflineEditsAndUploadFailures() throws {
        var random = Generator()
        var journal = Journal()
        var devices = [Device(), Device(), Device()]
        var created = Set<SyncKey>()
        var deleted = Set<SyncKey>()
        var stale = 0
        var interrupted = 0
        var lostReplies = 0
        for round in 0..<360 {
            for index in devices.indices {
                let keys = devices[index].local.keys.sorted { $0.id < $1.id }
                let action = random.pick(10)
                if keys.isEmpty || action < 3 {
                    let kind: SyncKind = random.pick(2) == 0 ? .notice : .asset
                    let key = devices[index].create(created.count, kind: kind)
                    created.insert(key)
                } else {
                    let key = keys[random.pick(keys.count)]
                    if action == 3 {
                        devices[index].local[key] = nil
                        deleted.insert(key)
                    } else if action < 7 {
                        devices[index].local[key]?.fields["amount"] = .integer(Int64(random.pick(500)))
                    } else {
                        let field = key.kind == .asset ? "name" : "memo"
                        devices[index].local[key]?.fields[field] = .string("Mục \(round)")
                    }
                }
            }
            let first = random.pick(3)
            let failure: Failure?
            if round.isMultiple(of: 30) {
                for _ in 0..<16 {
                    let key = devices[first].create(created.count, kind: .asset)
                    created.insert(key)
                }
                failure = .interrupted
            } else {
                failure = round.isMultiple(of: 7) ? .lostReply : nil
            }
            let batches = try devices[first].prepare(journal)
            if failure == nil && round.isMultiple(of: 3) {
                try devices[(first + 1) % 3].sync(&journal)
            }
            do {
                try devices[first].send(batches, to: &journal, failure: failure)
            } catch Failure.interrupted {
                interrupted += 1
            } catch Failure.lostReply {
                lostReplies += 1
            } catch Failure.stale {
                stale += 1
                try devices[first].sync(&journal)
            }
        }
        XCTAssertGreaterThan(stale, 0)
        XCTAssertEqual(interrupted, 12)
        XCTAssertGreaterThan(lostReplies, 0)
        for index in devices.indices { try devices[index].sync(&journal) }
        let settledHead = journal.head
        let expected = journal.records
        for index in devices.indices {
            XCTAssertTrue(try devices[index].prepare(journal).isEmpty)
            XCTAssertEqual(devices[index].cursor, settledHead)
            XCTAssertTrue(devices[index].local == expected, "Local state differs on device \(index)")
            XCTAssertTrue(devices[index].base == expected, "Base differs on device \(index)")
        }
        XCTAssertTrue(Set(expected.keys) == created.subtracting(deleted))
        XCTAssertEqual(journal.head, settledHead)
    }
}
