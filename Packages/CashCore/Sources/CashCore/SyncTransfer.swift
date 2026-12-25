import Foundation

extension SyncKey {
    func precedes(_ other: Self) -> Bool {
        if kind == other.kind { return id < other.id }
        let order = SyncKind.order
        let a = order.firstIndex(of: kind) ?? order.count
        let b = order.firstIndex(of: other.kind) ?? order.count
        return a == b ? kind.rawValue < other.kind.rawValue : a < b
    }
}

extension SyncChange {
    // Any prefix can become visible if a call fails midway. Remove dependants first.
    static func precedes(_ a: Self, _ b: Self) -> Bool {
        switch (a, b) {
        case (.upsert, .delete): return true
        case (.delete, .upsert): return false
        case (.upsert, .upsert): return a.key.precedes(b.key)
        case (.delete, .delete): return b.key.precedes(a.key)
        }
    }
}

public enum SyncUpload {
    /// Measures each encrypted base64 body once, in the order it will be sent.
    public static func batches(_ changes: [SyncChange], bodySize: (SyncChange) throws -> Int) throws -> [[SyncChange]] {
        var seen = Set<SyncKey>()
        var result: [[SyncChange]] = []
        var batch: [SyncChange] = []
        var characters = 0
        for change in changes.sorted(by: SyncChange.precedes) {
            try change.key.validate()
            guard change.key.kind.isKnown else { throw SyncError.invalidRecord }
            guard seen.insert(change.key).inserted else { throw SyncError.duplicate(change.key) }
            let size = try bodySize(change)
            guard size > 0 else { throw SyncError.invalidRecord }
            guard size <= 45_000 else { throw SyncError.tooLarge(change.key) }
            if batch.count == 1_000 || characters + size > 700_000 {
                result.append(batch)
                batch = []
                characters = 0
            }
            batch.append(change)
            characters += size
        }
        if !batch.isEmpty { result.append(batch) }
        return result
    }
}

public struct SyncPull: Sendable {
    public static let rowLimit = 100_000
    public private(set) var cursor: Int
    public private(set) var finished = false
    private var previousHead: Int
    private var count = 0

    public init(after: Int) {
        cursor = after
        previousHead = after
    }

    /// Check every page before merging anything. Sequences may have gaps when rows are replaced.
    /// A row another device replaces between two pages comes again: the later one counts.
    public mutating func accept(head: Int, more: Bool, rows: [(name: String, sequence: Int)]) throws {
        guard !finished, cursor >= 0, head >= previousHead else { throw SyncError.invalidPage }
        guard rows.count <= Self.rowLimit - count else { throw SyncError.pullLimit }
        var page = Set<String>()
        var last = cursor
        for (name, sequence) in rows {
            guard sequence > last, sequence <= head, page.insert(name).inserted,
                  name.utf8.count == 43, name.utf8.allSatisfy({
                      (65...90).contains($0) || (97...122).contains($0) ||
                      (48...57).contains($0) || $0 == 45 || $0 == 95
                  }) else { throw SyncError.invalidPage }
            last = sequence
        }
        guard more ? (!rows.isEmpty && last < head) : last == head else { throw SyncError.invalidPage }
        count += rows.count
        cursor = last
        previousHead = head
        finished = !more
    }
}
