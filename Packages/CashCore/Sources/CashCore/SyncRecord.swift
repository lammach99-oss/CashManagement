import Foundation

public struct SyncKind: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let category = Self(rawValue: "category")
    public static let asset = Self(rawValue: "asset")
    public static let credit = Self(rawValue: "credit")
    public static let rule = Self(rawValue: "rule")
    public static let budget = Self(rawValue: "budget")
    public static let recurring = Self(rawValue: "recurring")
    public static let gold = Self(rawValue: "gold")
    public static let notice = Self(rawValue: "notice")
    public static let gap = Self(rawValue: "gap")
    public static let day = Self(rawValue: "day")
    public static let summary = Self(rawValue: "summary")
    public static let assetCapital = Self(rawValue: "assetCapital")
    public static let assetChange = Self(rawValue: "assetChange")

    static let order: [Self] = [.category, .asset, .credit, .rule, .budget, .recurring,
                                .gold, .notice, .gap, .day, .summary, .assetCapital, .assetChange]
    public var isKnown: Bool { Self.order.contains(self) }
}

public struct SyncKey: Hashable, Sendable {
    public let kind: SyncKind
    public let id: String

    public init(kind: SyncKind, id: String) {
        self.kind = kind
        self.id = id
    }

    func validate() throws {
        guard !kind.rawValue.isEmpty, !kind.rawValue.utf8.contains(10), !id.isEmpty else {
            throw SyncError.invalidRecord
        }
    }
}

public enum SyncError: LocalizedError, Equatable, Sendable {
    case invalidRecord
    case duplicate(SyncKey)
    case tooLarge(SyncKey)
    case invalidPage
    case pullLimit

    public var errorDescription: String? {
        switch self {
        case .invalidRecord: return "Bản ghi đồng bộ không hợp lệ."
        case .duplicate: return "Có nhiều bản ghi đồng bộ cùng mã."
        case .tooLarge: return "Bản ghi quá lớn để đồng bộ."
        case .invalidPage: return "Dữ liệu đồng bộ trả về không đúng thứ tự hoặc không đầy đủ."
        case .pullLimit: return "Số bản ghi đồng bộ vượt quá giới hạn."
        }
    }
}

public enum SyncValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case double(Double)
    case string(String)
    case array([SyncValue])
    case object([String: SyncValue])

    public static func date(_ value: Date) -> Self { .double(value.timeIntervalSinceReferenceDate) }
    public static func data(_ value: Data) -> Self { .string(value.base64EncodedString()) }

    public var dateValue: Date? {
        let seconds: Double
        switch self {
        case .double(let value) where value.isFinite: seconds = value
        case .integer(let value):
            guard let exact = Double(exactly: value) else { return nil }
            seconds = exact
        default: return nil
        }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    public var dataValue: Data? {
        guard case .string(let text) = self, let data = Data(base64Encoded: text),
              data.base64EncodedString() == text else { return nil }
        return data
    }
}

public struct SyncRecord: Equatable, Sendable {
    public let key: SyncKey
    public var kind: SyncKind { key.kind }
    public var id: String { key.id }
    public var fields: [String: SyncValue]

    public init(kind: SyncKind, id: String, fields: [String: SyncValue]) {
        key = SyncKey(kind: kind, id: id)
        self.fields = fields
    }

    public init(decoding data: Data) throws {
        guard case .upsert(let record) = try SyncChange(decoding: data) else { throw SyncError.invalidRecord }
        self = record
    }

    public func encoded() throws -> Data { try SyncChange.upsert(self).encoded() }
}

public enum SyncChange: Equatable, Sendable {
    case upsert(SyncRecord)
    case delete(SyncKey)

    public var key: SyncKey {
        switch self {
        case .upsert(let record): return record.key
        case .delete(let key): return key
        }
    }

    public var record: SyncRecord? {
        guard case .upsert(let record) = self else { return nil }
        return record
    }

    public func encoded() throws -> Data {
        try key.validate()
        var row: [String: SyncValue] = ["v": .integer(1), "id": .string(key.id), "kind": .string(key.kind.rawValue)]
        switch self {
        case .upsert(let record):
            var fields = record.fields
            // 1.6 preserves unknown fields even when retyping a balance. Bind the bill to that exact reading.
            if record.kind == .credit, let bill = fields["billed"] {
                guard let typed = fields["typed"], let date = fields["typedAt"] else { throw SyncError.invalidRecord }
                fields["billed"] = .object(["amount": bill, "balance": typed, "at": date,
                                            "due": fields["dueDay"] ?? .null, "close": fields["statementDay"] ?? .null])
            }
            row["fields"] = .object(fields)
        case .delete: row["deleted"] = .bool(true)
        }
        return try SyncValue.object(row).encodedJSON()
    }

    public init(decoding data: Data) throws {
        guard case .object(let row) = try SyncValue.decodeJSON(data), row.count == 4,
              row["v"] == .integer(1), case .string(let kind)? = row["kind"],
              case .string(let id)? = row["id"] else { throw SyncError.invalidRecord }
        let key = SyncKey(kind: SyncKind(rawValue: kind), id: id)
        try key.validate()
        if case .object(var fields)? = row["fields"] {
            if key.kind == .credit, let bill = fields["billed"] {
                guard case .object(let reading) = bill, case .integer(let amount)? = reading["amount"],
                      case .integer(let balance)? = reading["balance"], let at = reading["at"],
                      at.dateValue != nil, amount >= 0, amount <= balance else { throw SyncError.invalidRecord }
                fields["billed"] = fields["typed"] == .integer(balance) && fields["typedAt"] == at
                    && reading["due"] == (fields["dueDay"] ?? .null)
                    && reading["close"] == (fields["statementDay"] ?? .null) ? .integer(amount) : nil
            }
            self = .upsert(SyncRecord(kind: key.kind, id: id, fields: fields))
        } else if row["deleted"] == .bool(true) {
            self = .delete(key)
        } else {
            throw SyncError.invalidRecord
        }
    }
}
