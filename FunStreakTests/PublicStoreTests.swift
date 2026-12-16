import CloudKit
import XCTest
@testable import FunStreak

/// Plan B P2: the public-store contract, on the fake (the CloudKit store follows the same rules; P0 probe checks them).
final class PublicStoreTests: XCTestCase {
    private var db: InMemoryPublicDB!
    private var alex: InMemoryPublicStore!
    private var sam: InMemoryPublicStore!

    override func setUp() {
        db = InMemoryPublicDB(now: { Date(timeIntervalSince1970: 1_800_000_000) })
        alex = db.store(for: "_alex")
        sam = db.store(for: "_sam")
    }

    func testTheServerSetsTheCreatorAndOnlyTheCreatorMayChangeOrDelete() async throws {
        let saved = try await alex.save(recordName: "r1", tag: "t", box: Data([1]))
        XCTAssertEqual(saved.creator, "_alex")
        do { try await sam.save(recordName: "r1", tag: "t", box: Data([2])); XCTFail("foreign update") }
        catch BackendError.permissionDenied {}
        do { try await sam.delete(recordName: "r1"); XCTFail("foreign delete") }
        catch BackendError.permissionDenied {}
        try await alex.save(recordName: "r1", tag: "t", box: Data([3]))
        let found = try await sam.query(tag: "t", creator: nil)
        XCTAssertEqual(found.map(\.box), [Data([3])], "the creator replaced it")
        try await alex.delete(recordName: "r1")
        try await alex.delete(recordName: "r1")     // gone already = fine
        let after = try await sam.query(tag: "t", creator: nil)
        XCTAssertTrue(after.isEmpty)
    }

    func testQueriesFilterByCreatorAndCapAFlood() async throws {
        try await alex.save(recordName: "a", tag: "t", box: Data([1]))
        db.flood(tag: "t", count: 500, by: "_troll")
        let open = try await sam.query(tag: "t", creator: nil)
        XCTAssertEqual(open.count, PublicStoreLimits.pageSize * PublicStoreLimits.openPages, "bounded cost")
        let alexOnly = try await sam.query(tag: "t", creator: "_alex")
        XCTAssertEqual(alexOnly.map(\.recordName), ["a"], "a per-creator query is never flooded")
    }

    func testAFreshRecordCanBeMissingFromQueriesForAWhile() async throws {
        db.queryLag = 2
        try await alex.save(recordName: "a", tag: "t", box: Data([1]))
        let q1 = try await sam.query(tag: "t", creator: nil)
        let q2 = try await sam.query(tag: "t", creator: nil)
        let q3 = try await sam.query(tag: "t", creator: nil)
        XCTAssertEqual([q1.count, q2.count, q3.count], [0, 0, 1])
        let mine = try await alex.query(tag: "t", creator: nil)
        XCTAssertEqual(mine.count, 1, "the writer sees its own record")
    }

    func testReadsWorkSignedOutButWritesDoNot() async throws {
        try await alex.save(recordName: "a", tag: "t", box: Data([1]))
        let guest = db.store(for: nil)
        let found = try await guest.query(tag: "t", creator: nil)
        XCTAssertEqual(found.count, 1)
        do { try await guest.save(recordName: "g", tag: "t", box: Data()); XCTFail() } catch BackendError.notSignedIn {}
    }

    func testQueryMineFindsEveryTagAndSubscriptionsAreIdempotent() async throws {
        try await alex.save(recordName: "a", tag: "t1", box: Data())
        try await alex.save(recordName: "b", tag: "t2", box: Data())
        try await sam.save(recordName: "c", tag: "t1", box: Data())
        let mine = try await alex.queryMine()
        XCTAssertEqual(Set(mine.map(\.recordName)), ["a", "b"])
        try await alex.subscribe(tag: "t1"); try await alex.subscribe(tag: "t1")
        XCTAssertEqual(db.subscriptions["_alex"], ["t1"])
        try await alex.unsubscribe(tag: "t1")
        XCTAssertEqual(db.subscriptions["_alex"], [])
    }

    func testAFailureIsThrownOnceThenWorks() async throws {
        db.failNext = .rateLimited
        do { try await alex.save(recordName: "a", tag: "t", box: Data()); XCTFail() } catch BackendError.rateLimited {}
        try await alex.save(recordName: "a", tag: "t", box: Data())
    }

    func testTheCloudKitStoreMapsDefaultOwnerToMe() {
        XCTAssertEqual(CloudKitPublicStore.creator("__defaultOwner__", me: "_me"), "_me")
        XCTAssertEqual(CloudKitPublicStore.creator(CKCurrentUserDefaultName, me: "_me"), "_me")
        XCTAssertEqual(CloudKitPublicStore.creator("_other", me: "_me"), "_other")
        XCTAssertEqual(CloudKitPublicStore.creator(nil, me: "_me"), "")
    }
}
