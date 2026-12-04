import CloudKit
import XCTest
@testable import FunStreak

/// `FSRecord.payload` was deployed to Production as Bytes (List). Writes must be that shape; reads accept it and the
/// older plain Bytes.
final class PayloadFieldTests: XCTestCase {
    private let data = Data(#"{"a":1}"#.utf8)

    func testAWriteIsAOneElementListOfBytes() {
        let r = CKRecord(recordType: CloudKitBackend.recordType)
        CloudKitBackend.fill(r, kind: "result", payload: data)
        XCTAssertEqual(r["payload"] as? [Data], [data])
        XCTAssertNil(r["payload"] as? Data, "never plain Bytes")
        XCTAssertEqual(r["kind"] as? String, "result")
    }

    func testBothShapesRead() {
        XCTAssertEqual(PayloadField.data(from: [data] as NSArray), data)
        XCTAssertEqual(PayloadField.data(from: [data, Data("x".utf8)] as NSArray), data, "extras are ignored")
        XCTAssertEqual(PayloadField.data(from: data as NSData), data, "old Development records")
        let r = CKRecord(recordType: CloudKitBackend.recordType)
        CloudKitBackend.fill(r, kind: "k", payload: data)
        XCTAssertEqual(PayloadField.data(from: r["payload"]), data, "round trip")
    }

    func testAnythingElseIsInvalid() {
        XCTAssertNil(PayloadField.data(from: nil))
        XCTAssertNil(PayloadField.data(from: [] as NSArray))
        XCTAssertNil(PayloadField.data(from: "text" as NSString))
        XCTAssertNil(PayloadField.data(from: ["text"] as NSArray))
        XCTAssertNil(PayloadField.data(from: 7 as NSNumber))
    }
}
