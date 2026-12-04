import CloudKit
import XCTest
@testable import FunStreak

/// Plan B P0: the public-DB probe writes the exact SSBox shape and reports every step, without iCloud.
final class PublicDBProbeTests: XCTestCase {
    private final class FakeDB: ProbeDatabase {
        var records: [String: CKRecord] = [:]
        var subscriptions: Set<String> = []
        var failSave: Error?
        var queryFinds = true
        /// Queries miss a fresh record this many times first (eventual consistency).
        var lagQueries = 0
        var subscriptionCap = Int.max
        var queries = 0

        func save(_ record: CKRecord) async throws -> CKRecord {
            if let failSave { throw failSave }
            records[record.recordID.recordName] = record
            return record
        }
        var lastCreatorFilter: CKRecord.ID?
        func query(tag: String, creator: CKRecord.ID?) async throws -> [String] {
            queries += 1
            lastCreatorFilter = creator
            if queries <= lagQueries { return [] }
            return queryFinds ? records.values.filter { $0["tag"] as? String == tag }.map(\.recordID.recordName) : []
        }
        func saveSubscription(_ s: CKSubscription) async throws {
            if subscriptions.count >= subscriptionCap { throw CKError(.limitExceeded) }
            subscriptions.insert(s.subscriptionID)
        }
        func deleteSubscription(_ id: CKSubscription.ID) async throws { subscriptions.remove(id) }
        func delete(_ id: CKRecord.ID) async throws { records[id.recordName] = nil }
    }

    private func run(_ db: FakeDB, tag: String) async -> [PublicDBProbe.Line] {
        await PublicDBProbe.run(db, myUserID: { "_me" }, pause: { _ in }, tag: tag, bigBoxBytes: 1000)
    }

    func testTheRecordHasExactlyTagStringAndBoxBytes() {
        let r = PublicDBProbe.makeRecord(tag: "abc", box: Data([1, 2, 3]))
        XCTAssertEqual(r.recordType, "SSBox")
        XCTAssertEqual(Set(r.allKeys()), ["tag", "box"])
        XCTAssertEqual(r["tag"] as? String, "abc")
        XCTAssertEqual(r["box"] as? Data, Data([1, 2, 3]), "single Bytes, not a list")
        XCTAssertNil(r["box"] as? [Data])
        XCTAssertEqual(r.recordID.zoneID, CKRecordZone.default().zoneID, "public DB has only the default zone")
    }

    func testTheSubscriptionIsSilentAndFiltersOnTag() {
        let s = PublicDBProbe.makeSubscription(tag: "abc")
        XCTAssertEqual(s.recordType, "SSBox")
        XCTAssertEqual(s.predicate, NSPredicate(format: "tag == %@", "abc"))
        XCTAssertEqual(s.notificationInfo?.shouldSendContentAvailable, true)
        XCTAssertNil(s.notificationInfo?.alertBody, "nothing shown to the person")
    }

    func testAFullRunPassesEveryStepAndCleansUp() async {
        let db = FakeDB()
        let lines = await run(db, tag: "t1")
        XCTAssertEqual(lines.map(\.step), [.publicSave, .publicDefaultOwner, .publicQuery, .publicCreatorQuery, .publicBigRecord,
                                             .publicDelete, .publicSubscribe, .publicUnsubscribe, .publicSubscriptionCap, .publicDelete])
        XCTAssertTrue(lines.allSatisfy(\.passed), "\(lines)")
        XCTAssertTrue(db.records.isEmpty, "the record is deleted again")
        XCTAssertTrue(db.subscriptions.isEmpty, "the subscription is deleted again")
    }

    func testAFailedSaveNamesItsCodeAndSkipsTheRecordSteps() async {
        let db = FakeDB()
        db.failSave = CKError(.permissionFailure)
        let lines = await run(db, tag: "t2")
        XCTAssertEqual(lines.first?.step, .publicSave)
        XCTAssertEqual(lines.first?.passed, false)
        XCTAssertTrue(lines.first?.detail.contains("10 permissionFailure") == true, lines.first?.detail ?? "")
        XCTAssertFalse(lines.contains { $0.step == .publicQuery || $0.step == .publicDelete }, "no query or delete without a record")
        XCTAssertTrue(lines.contains { $0.step == .publicSubscribe }, "the subscription is still tried")
    }

    func testAQueryThatDoesNotFindTheRecordFails() async {
        let db = FakeDB()
        db.queryFinds = false                // e.g. no QUERYABLE index on tag yet
        let lines = await run(db, tag: "t3")
        XCTAssertEqual(lines.first { $0.step == .publicQuery }?.passed, false)
        XCTAssertTrue(db.records.isEmpty, "still cleaned up")
    }

    func testAQueryThatLagsIsRetriedAndReportsTheTry() async {
        let db = FakeDB()
        db.lagQueries = 3
        let lines = await run(db, tag: "t4")
        XCTAssertEqual(lines.first { $0.step == .publicQuery }?.detail, "found by tag on try 4 of 10")
    }

    func testTheCreatorQueryFiltersOnMyUserID() async {
        let db = FakeDB()
        let lines = await run(db, tag: "t5")
        XCTAssertEqual(lines.first { $0.step == .publicCreatorQuery }?.passed, true)
        XCTAssertEqual(db.lastCreatorFilter?.recordName, "_me")
    }

    func testASubscriptionCapIsReportedAndCleanedUp() async {
        let db = FakeDB()
        db.subscriptionCap = 3
        let lines = await run(db, tag: "t6")
        let cap = lines.first { $0.step == .publicSubscriptionCap }
        XCTAssertEqual(cap?.passed, false)
        XCTAssertTrue(cap?.detail.contains("27 limitExceeded") == true, cap?.detail ?? "")
        XCTAssertTrue(db.subscriptions.isEmpty, "the ones that saved are deleted again")
    }
}
