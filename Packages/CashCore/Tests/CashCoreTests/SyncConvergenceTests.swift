import CashCore
import XCTest

final class SyncConvergenceTests: XCTestCase {
    private enum Failure: Error, Equatable { case stale, interrupted }

    private struct Sheet {
        struct Row {
            let name: String
            let sequence: Int
            let change: SyncChange
        }

        var rows: [SyncKey: Row] = [:]
        var head: Int { rows.values.map(\.sequence).max() ?? 0 }
        var records: [SyncKey: SyncRecord] { rows.compactMapValues { $0.change.record } }

        mutating func push(_ batch: [SyncChange], after: Int, interruptAfter: Int? = nil) throws -> Int {
            guard head == after else { throw Failure.stale }
            for (offset, change) in batch.enumerated() {
                let sequence = after + offset + 1
                let digits = String(sequence)
                let name = rows[change.key]?.name ?? (String(repeating: "x", count: 43 - digits.count) + digits)
                rows[change.key] = Row(name: name, sequence: sequence, change: change)
                if interruptAfter == offset + 1 { throw Failure.interrupted }
            }
            return head
        }
    }

    private struct Device {
        var local: [SyncKey: SyncRecord] = [:]
        var base: [SyncKey: SyncRecord] = [:]
        var cursor = 0

        mutating func prepare(_ sheet: Sheet) throws -> [[SyncChange]] {
            var pull = SyncPull(after: cursor)
            var changes: [SyncChange] = []
            let head = sheet.head
            let rows = sheet.rows.values.filter { $0.sequence > cursor }.sorted { $0.sequence < $1.sequence }
            var pending = rows[...]
            repeat {
                let page = pending.prefix(7)
                pending = pending.dropFirst(page.count)
                try pull.accept(head: head, more: !pending.isEmpty, rows: page.map { ($0.name, $0.sequence) })
                changes.append(contentsOf: page.map(\.change))
            } while !pull.finished
            let plan = try SyncMerge(base: Array(base.values), local: Array(local.values), remote: changes)
            for change in plan.apply { local[change.key] = change.record }
            base = Dictionary(uniqueKeysWithValues: plan.base.map { ($0.key, $0) })
            cursor = pull.cursor
            return try SyncUpload.batches(plan.upload) { _ in 44_000 }
        }

        mutating func send(_ batches: [[SyncChange]], to sheet: inout Sheet, interruptAfter: Int? = nil) throws {
            for batch in batches {
                let head = try sheet.push(batch, after: cursor, interruptAfter: interruptAfter)
                for change in batch { base[change.key] = change.record }
                cursor = head
            }
        }

        mutating func sync(_ sheet: inout Sheet) throws {
            let batches = try prepare(sheet)
            try send(batches, to: &sheet)
        }

        mutating func create(_ id: Int, kind: SyncKind) -> SyncKey {
            let record = SyncRecord(kind: kind, id: String(id), fields: ["amount": .integer(Int64(id))])
            local[record.key] = record
            return record.key
        }
    }

    func testInterruptedPushRecoversOnlyUnwrittenRowsAndKeepsANewerEdit() throws {
        var sheet = Sheet()
        var first = Device()
        var second = Device()
        let keys = (0..<20).map { first.create($0, kind: .asset) }
        let batches = try first.prepare(sheet)
        XCTAssertEqual(batches.map(\.count), [15, 5])
        XCTAssertThrowsError(try first.send(batches, to: &sheet, interruptAfter: 2)) {
            XCTAssertEqual($0 as? Failure, .interrupted)
        }
        XCTAssertEqual(sheet.head, 2)
        XCTAssertEqual(first.cursor, 0)
        XCTAssertTrue(first.base.isEmpty)
        try second.sync(&sheet)
        second.local[keys[0]]?.fields["name"] = .string("Ví nhỏ")
        try second.sync(&sheet)
        let repair = try first.prepare(sheet)
        XCTAssertEqual(repair.flatMap { $0 }.count, 18)
        XCTAssertEqual(first.local[keys[0]]?.fields["name"], .string("Ví nhỏ"))
        try first.send(repair, to: &sheet)
        try second.sync(&sheet)
        XCTAssertEqual(sheet.head, 21)
        XCTAssertEqual(sheet.records.count, 20)
        XCTAssertEqual(first.local, sheet.records)
        XCTAssertEqual(second.local, first.local)
        XCTAssertTrue(try first.prepare(sheet).isEmpty)
    }

    private struct Generator {
        var state: UInt64 = 0x51_7A_2D
        mutating func pick(_ count: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 32) % UInt64(count))
        }
    }

    func testThreeDevicesConvergeAfterSeededOfflineEditsAndStalePushes() throws {
        var random = Generator()
        var sheet = Sheet()
        var devices = [Device(), Device(), Device()]
        var created = Set<SyncKey>()
        var deleted = Set<SyncKey>()
        var stale = 0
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
            let batches = try devices[first].prepare(sheet)
            if round.isMultiple(of: 3) {
                try devices[(first + 1) % 3].sync(&sheet)
            }
            do {
                try devices[first].send(batches, to: &sheet)
            } catch Failure.stale {
                stale += 1
                try devices[first].sync(&sheet)
            }
        }
        XCTAssertGreaterThan(stale, 0)
        for index in devices.indices { try devices[index].sync(&sheet) }
        let settledHead = sheet.head
        for index in devices.indices {
            XCTAssertTrue(try devices[index].prepare(sheet).isEmpty)
            XCTAssertEqual(devices[index].cursor, settledHead)
            XCTAssertEqual(devices[index].local, sheet.records)
            XCTAssertEqual(devices[index].base, sheet.records)
        }
        XCTAssertEqual(Set(sheet.records.keys), created.subtracting(deleted))
        XCTAssertEqual(sheet.head, settledHead)
    }
}
