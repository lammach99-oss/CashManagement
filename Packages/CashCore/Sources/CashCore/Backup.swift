import Foundation

// v1, big endian. The entire fixed header is AES-GCM additional authenticated data.
public struct BackupHeader: Equatable, Sendable {
    private static let prefix: [UInt8] = [83, 71, 68, 66, 1] // SGDB, version
    public static let length = 33
    public static let rounds: UInt32 = 600_000
    public static let maxOriginal = 64 * 1024 * 1024
    public static let maxBytes = 16 * 1024 * 1024
    public static let partSize = 45_000

    public let build: UInt32
    public let salt: Data
    public let originalBytes: Int

    public init?(build: UInt32, salt: Data, originalBytes: Int) {
        guard build > 0, salt.count == 16, (1...Self.maxOriginal).contains(originalBytes) else { return nil }
        self.build = build
        self.salt = salt
        self.originalBytes = originalBytes
    }

    public var data: Data {
        var result = Data(Self.prefix)
        func append(_ value: UInt32) {
            withUnsafeBytes(of: value.bigEndian) { result.append(contentsOf: $0) }
        }
        append(build)
        result.append(salt)
        append(Self.rounds)
        append(UInt32(originalBytes))
        return result
    }

    public init?(data: Data) {
        guard data.count == Self.length, data.starts(with: Self.prefix) else { return nil }
        let bytes = Array(data)
        func number(_ start: Int) -> UInt32 {
            bytes[start..<(start + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
        }
        guard number(25) == Self.rounds else { return nil }
        self.init(build: number(5), salt: Data(bytes[9..<25]), originalBytes: Int(number(29)))
    }

    public static func partCount(bytes: Int) -> Int? {
        guard bytes > length + 12 + 16, bytes <= maxBytes else { return nil }
        return ((bytes + 2) / 3 * 4 + partSize - 1) / partSize
    }

    public static func parts(_ file: Data) -> [String]? {
        guard partCount(bytes: file.count) != nil else { return nil }
        let step = partSize / 4 * 3
        return stride(from: file.startIndex, to: file.endIndex, by: step).map {
            file[$0..<min($0 + step, file.endIndex)].base64EncodedString()
        }
    }
}

public enum BackupSchedule {
    public static func due(last: Date?, revision: String?, uploaded: String?, now: Date, calendar: Calendar) -> Bool {
        due(last: last, changed: last == nil || revision != uploaded, now: now, calendar: calendar)
    }

    public static func due(last: Date?, changed: Bool, now: Date, calendar: Calendar) -> Bool {
        guard changed else { return false }
        guard let last else { return true }
        return last < calendar.startOfDay(for: now)
    }
}

public enum LockTiming {
    public static func expired(after elapsed: Duration) -> Bool { elapsed >= .seconds(60) }
}

public struct BackupCopy: Identifiable, Hashable, Decodable {
    public let id: String
    public let date: Date
    public let bytes: Int
    public let appVersion: String

    private enum CodingKeys: String, CodingKey { case id, date, bytes, appVersion }

    public init(from decoder: Decoder) throws {
        let row = try decoder.container(keyedBy: CodingKeys.self)
        id = try row.decode(String.self, forKey: .id)
        let milliseconds = try row.decode(Int64.self, forKey: .date)
        date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        bytes = try row.decode(Int.self, forKey: .bytes)
        appVersion = try row.decode(String.self, forKey: .appVersion)
        guard id.utf8.count == 36, UUID(uuidString: id) != nil,
              milliseconds > 0, date <= Date().addingTimeInterval(86400),
              BackupHeader.partCount(bytes: bytes) != nil, appVersion.utf8.count <= 20,
              appVersion.range(of: #"^[0-9]+(?:\.[0-9]+)*\z"#, options: .regularExpression) != nil
        else { throw CocoaError(.fileReadCorruptFile) }
    }
}

public struct BackupCopies: Decodable {
    public let copies: [BackupCopy]
    public let hasEntries: Bool

    public init(from decoder: Decoder) throws {
        var rows = try decoder.unkeyedContainer()
        hasEntries = !rows.isAtEnd
        var valid: [BackupCopy] = []
        while !rows.isAtEnd {
            let row = try rows.superDecoder()
            if let copy = try? BackupCopy(from: row) { valid.append(copy) }
        }
        var ids = Set<String>()
        copies = Array(valid.sorted { $0.date > $1.date }
            .filter { ids.insert($0.id.lowercased()).inserted }.prefix(7))
    }
}
