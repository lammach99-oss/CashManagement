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
    public static func due(last: Date?, changed: Bool, now: Date, calendar: Calendar) -> Bool {
        guard changed else { return false }
        guard let last else { return true }
        return last < calendar.startOfDay(for: now)
    }
}

public enum LockTiming {
    public static func expired(after elapsed: Duration) -> Bool { elapsed >= .seconds(60) }
}
