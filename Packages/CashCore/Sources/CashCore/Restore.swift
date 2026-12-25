import Foundation

public enum RestoreState {
    case idle, preparing, staged

    public var blocksWrites: Bool { self != .idle }

    public static func canCreate(hadStore: Bool, previous: Bool, staged: Bool) -> Bool {
        !hadStore && !previous && !staged
    }
}

public enum SheetRestore {
    public static func shouldProbe(hasLocalData: Bool, freshID: UUID?, localID: UUID?) -> Bool {
        !hasLocalData && (freshID == nil || freshID != localID)
    }

    public static func shouldWait(hasBackups: Bool, hasData: Bool) -> Bool {
        hasBackups || hasData
    }

    public static func waiting(_ pending: UUID?, completed: UUID?) -> Bool {
        pending != nil && pending != completed
    }
}

public struct RestoreInbox {
    public static let capacity = 256
    public static let byteLimit = 1024 * 1024

    private struct Item: Codable {
        let id: String
        let source: String
        let title, subtitle, body: String
        let receivedAt: Date
    }

    private var items: [Item] = []
    public var isEmpty: Bool { items.isEmpty }

    public init() {}

    public init(data: Data) throws {
        guard data.count <= Self.byteLimit else { throw CocoaError(.fileReadTooLarge) }
        items = try JSONDecoder().decode([Item].self, from: data)
        guard items.count <= Self.capacity, Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ UUID(uuidString: $0.id) != nil && BankSource(rawValue: $0.source) != nil })
        else { throw CocoaError(.fileReadCorruptFile) }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(items)
        guard data.count <= Self.byteLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        return data
    }

    public mutating func append(_ input: BankNotice) throws {
        guard items.count < Self.capacity else { throw CocoaError(.fileWriteOutOfSpace) }
        var next = self
        next.items.append(Item(id: UUID().uuidString, source: input.source.rawValue, title: input.title,
                               subtitle: input.subtitle, body: input.body, receivedAt: input.receivedAt))
        _ = try next.encoded()
        self = next
    }

    // A crash after record() but before persist() retries the same sync ID.
    public mutating func replay(record: (String, BankNotice) throws -> Void,
                                persist: (Data) throws -> Void) throws {
        while let item = items.first {
            guard let source = BankSource(rawValue: item.source) else { throw CocoaError(.fileReadCorruptFile) }
            try record(item.id, BankNotice(source: source, title: item.title, subtitle: item.subtitle,
                                          body: item.body, receivedAt: item.receivedAt))
            var next = self
            next.items.removeFirst()
            try persist(next.encoded())
            self = next
        }
    }
}

public enum CoverScene: Int {
    case disconnected, background, inactive, active

    public static func preferred(_ scenes: [Self], current: Int? = nil) -> Int? {
        guard let best = scenes.map(\.rawValue).max(), best > Self.disconnected.rawValue else { return nil }
        if let current, scenes.indices.contains(current), scenes[current].rawValue == best { return current }
        return scenes.firstIndex { $0.rawValue == best }
    }
}

public enum NoticePrivacy {
    public static func text(_ value: String, hidden: Bool, typed: Bool, understood: Bool = true) -> String {
        guard hidden, !typed else { return value }
        guard understood else { return "Thông báo chưa đọc được" }
        // Even a short ungrouped number can be an amount in a bank message.
        return value.replacingOccurrences(of: #"\p{Nd}+(?:[.,\s'’]+\p{Nd}+)*"#,
                                          with: "•••", options: .regularExpression)
    }
}
