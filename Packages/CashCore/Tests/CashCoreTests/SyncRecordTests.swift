import CashCore
import Foundation
import XCTest

final class SyncRecordTests: XCTestCase {
    func testCanonicalWireFormatAndExactTypes() throws {
        let values: [SyncValue] = [.bool(true), .integer(1), .double(1), .bool(false), .integer(0),
                                   .double(-0.0), .integer(9_007_199_254_740_993), .integer(.min), .integer(.max)]
        let record = SyncRecord(kind: .notice, id: "a", fields: [
            "z": .array(values), "a": .object(["x": .null, "b": .string("Chợ\n\"/")])
        ])
        let bytes = try record.encoded()
        let expected = #"{"fields":{"a":{"b":"Chợ\n\"/","x":null},"z":[true,1,1.0,false,0,-0.0,9007199254740993,-9223372036854775808,9223372036854775807]},"id":"a","kind":"notice","v":1}"#
        XCTAssertEqual(bytes, Data(expected.utf8))
        let decoded = try SyncRecord(decoding: bytes)
        XCTAssertEqual(decoded, record)
        XCTAssertEqual(try decoded.encoded(), bytes)
        XCTAssertEqual(try SyncChange(decoding: bytes), .upsert(record))
    }

    func testUnknownKindEscapesDeletionAndBinaryData() throws {
        let data = Data(UInt8.min...UInt8.max)
        let row = SyncRecord(kind: .init(rawValue: "future"), id: "a", fields: [
            "data": .data(data), "text": .string("\u{0}\\🍐")
        ])
        let decoded = try SyncRecord(decoding: row.encoded())
        XCTAssertEqual(decoded, row)
        XCTAssertEqual(decoded.fields["data"]?.dataValue, data)
        XCTAssertNil(SyncValue.string("??").dataValue)
        XCTAssertNil(SyncValue.bool(true).dateValue)
        let deletion = SyncChange.delete(row.key)
        XCTAssertEqual(try SyncChange(decoding: deletion.encoded()), deletion)
        XCTAssertThrowsError(try SyncRecord(decoding: deletion.encoded()))
    }

    func testDateRoundTripPreservesBits() throws {
        for seconds in [0.0, -1, 0.1, 812_345_678.9876543, Double.leastNonzeroMagnitude, 1e25] {
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            let row = SyncRecord(kind: .credit, id: "c", fields: ["updatedAt": .date(date)])
            let decoded = try SyncRecord(decoding: row.encoded())
            XCTAssertEqual(decoded.fields["updatedAt"]?.dateValue?.timeIntervalSinceReferenceDate.bitPattern,
                           date.timeIntervalSinceReferenceDate.bitPattern)
        }
    }

    func testRejectsCorruptOrAmbiguousRows() {
        for suffix in [#""fields":null"#, #""fields":[]"#, #""deleted":1"#, #""deleted":false"#,
                       #""deleted":true,"fields":{}"#, #""fields":{},"v":1"#, #""fields":{},"extra":1"#,
                       #""fields":{"a":1,"a":2}"#, #""fields":{"x":9223372036854775808}"#,
                       #""fields":{"x":-9223372036854775809}"#, #""fields":{"x":1e400}"#,
                       #""fields":{"x":1e-400}"#, #""fields":{"x":1.}"#, #""fields":{"x":01}"#, #""fields":{"x":[1,]}"#] {
            let json = #"{"v":1,"kind":"asset","id":"a",\#(suffix)}"#
            XCTAssertThrowsError(try SyncChange(decoding: Data(json.utf8)))
        }
        for json in [#"{"v":2,"kind":"asset","id":"a","deleted":true}"#,
                     #"{"v":true,"kind":"asset","id":"a","deleted":true}"#,
                     #"{"v":1,"kind":"asset","id":"","fields":{}}"#,
                     #"{"v":1,"kind":"x\ny","id":"a","fields":{}}"#,
                     #"{"v":1,"kind":"asset","id":"a","fields":{}} []"#,
                     #"{"v":1,"kind":"asset","id":"a"}"#] {
            XCTAssertThrowsError(try SyncChange(decoding: Data(json.utf8)))
        }
        let nesting = String(repeating: "[", count: 70) + "0" + String(repeating: "]", count: 70)
        let deep = #"{"v":1,"kind":"asset","id":"a","fields":{"x":\#(nesting)}}"#
        XCTAssertThrowsError(try SyncChange(decoding: Data(deep.utf8)))
        XCTAssertThrowsError(try SyncRecord(kind: .asset, id: "a", fields: ["x": .double(.nan)]).encoded())
    }
}
