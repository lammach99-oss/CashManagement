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

public enum SyncUpload {
    /// Measures each encrypted base64 body once, in the order it will be sent.
    public static func batches(_ changes: [SyncChange], bodySize: (SyncChange) throws -> Int) throws -> [[SyncChange]] {
        var seen = Set<SyncKey>()
        var result: [[SyncChange]] = []
        var batch: [SyncChange] = []
        var characters = 0
        for change in changes.sorted(by: { $0.key.precedes($1.key) }) {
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

    public init(after: Int) {
        cursor = after
        previousHead = after
    }

    public mutating func accept(head: Int, more: Bool, sequences: [Int]) throws {
        guard !finished, cursor >= 0, head >= previousHead else { throw SyncError.invalidPage }
        guard head <= Self.rowLimit else { throw SyncError.pullLimit }
        var last = cursor
        for sequence in sequences {
            guard last < head, sequence == last + 1 else { throw SyncError.invalidPage }
            last = sequence
        }
        guard more == (last < head), !more || !sequences.isEmpty else { throw SyncError.invalidPage }
        cursor = last
        previousHead = head
        finished = !more
    }
}
