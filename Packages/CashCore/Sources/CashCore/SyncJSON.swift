import Foundation

// Keep the numeric token until its type is known. Trying Int64 then Double can
// silently round an overflowing integer, or turn an integral Date into an Int64.
extension SyncValue {
    func encodedJSON() throws -> Data {
        var text = ""
        try write(to: &text, depth: 0)
        return Data(text.utf8)
    }

    static func decodeJSON(_ data: Data) throws -> SyncValue {
        var reader = SyncJSON(bytes: Array(data)[...])
        let value = try reader.value(depth: 0)
        reader.skipSpace()
        guard reader.bytes.isEmpty else { throw SyncError.invalidRecord }
        return value
    }

    private func write(to text: inout String, depth: Int) throws {
        guard depth <= 64 else { throw SyncError.invalidRecord }
        switch self {
        case .null: text += "null"
        case .bool(let value): text += value ? "true" : "false"
        case .integer(let value): text += String(value)
        case .double(let value):
            guard value.isFinite else { throw SyncError.invalidRecord }
            text += String(value)
        case .string(let value):
            text += "\""
            for scalar in value.unicodeScalars {
                switch scalar {
                case "\"": text += "\\\""
                case "\\": text += "\\\\"
                case "\n": text += "\\n"
                case "\r": text += "\\r"
                case "\t": text += "\\t"
                case _ where scalar.value < 32:
                    text += "\\u00" + (scalar.value < 16 ? "0" : "") + String(scalar.value, radix: 16)
                default: text.unicodeScalars.append(scalar)
                }
            }
            text += "\""
        case .array(let items):
            text += "["
            for (index, item) in items.enumerated() {
                if index > 0 { text += "," }
                try item.write(to: &text, depth: depth + 1)
            }
            text += "]"
        case .object(let fields):
            text += "{"
            for (index, pair) in fields.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }).enumerated() {
                if index > 0 { text += "," }
                try SyncValue.string(pair.key).write(to: &text, depth: depth)
                text += ":"
                try pair.value.write(to: &text, depth: depth + 1)
            }
            text += "}"
        }
    }
}

private struct SyncJSON {
    var bytes: ArraySlice<UInt8>

    mutating func skipSpace() {
        while let byte = bytes.first, byte == 32 || byte == 9 || byte == 10 || byte == 13 {
            bytes.removeFirst()
        }
    }

    private mutating func take(_ char: Unicode.Scalar) -> Bool {
        guard bytes.first == UInt8(ascii: char) else { return false }
        bytes.removeFirst()
        return true
    }

    mutating func value(depth: Int) throws -> SyncValue {
        guard depth <= 64 else { throw SyncError.invalidRecord }
        skipSpace()
        if take("{") {
            var fields: [String: SyncValue] = [:]
            skipSpace()
            if take("}") { return .object(fields) }
            repeat {
                skipSpace()
                let key = try string()
                skipSpace()
                guard fields[key] == nil, take(":") else { throw SyncError.invalidRecord }
                fields[key] = try value(depth: depth + 1)
                skipSpace()
            } while take(",")
            guard take("}") else { throw SyncError.invalidRecord }
            return .object(fields)
        }
        if take("[") {
            var items: [SyncValue] = []
            skipSpace()
            if take("]") { return .array(items) }
            repeat {
                items.append(try value(depth: depth + 1))
                skipSpace()
            } while take(",")
            guard take("]") else { throw SyncError.invalidRecord }
            return .array(items)
        }
        if bytes.first == UInt8(ascii: "\"") { return .string(try string()) }
        if bytes.starts(with: "true".utf8) {
            bytes.removeFirst(4)
            return .bool(true)
        }
        if bytes.starts(with: "false".utf8) {
            bytes.removeFirst(5)
            return .bool(false)
        }
        if bytes.starts(with: "null".utf8) {
            bytes.removeFirst(4)
            return .null
        }
        return try number()
    }

    private mutating func string() throws -> String {
        let token = bytes
        let start = bytes.startIndex
        guard take("\"") else { throw SyncError.invalidRecord }
        var escaped = false
        while let byte = bytes.popFirst(), byte >= 32 {
            if byte == UInt8(ascii: "\"") {
                let end = bytes.startIndex
                if escaped {
                    let data = Data(token[start..<end])
                    guard let text = try? JSONDecoder().decode(String.self, from: data) else {
                        throw SyncError.invalidRecord
                    }
                    return text
                }
                guard let text = String(bytes: token[(start + 1)..<(end - 1)], encoding: .utf8) else {
                    throw SyncError.invalidRecord
                }
                return text
            }
            if byte == UInt8(ascii: "\\") {
                escaped = true
                guard bytes.popFirst() != nil else { throw SyncError.invalidRecord }
            }
        }
        throw SyncError.invalidRecord
    }

    private mutating func digits() throws {
        let start = bytes.startIndex
        while let byte = bytes.first, (48...57).contains(byte) { bytes.removeFirst() }
        guard bytes.startIndex > start else { throw SyncError.invalidRecord }
    }

    private mutating func number() throws -> SyncValue {
        let token = bytes
        _ = take("-")
        if !take("0") { try digits() }
        let fraction = take(".")
        if fraction { try digits() }
        let significand = token[..<bytes.startIndex]
        let exponent = take("e") || take("E")
        if exponent {
            if !take("-") { _ = take("+") }
            try digits()
        }
        let text = String(decoding: token[..<bytes.startIndex], as: UTF8.self)
        if fraction || exponent {
            guard let value = Double(text), value.isFinite,
                  value != 0 || !significand.contains(where: { (49...57).contains($0) }) else {
                throw SyncError.invalidRecord
            }
            return .double(value)
        }
        guard let value = Int64(text) else { throw SyncError.invalidRecord }
        return .integer(value)
    }
}
