import CryptoKit
import XCTest
@testable import FunStreak

/// Feed F3 (docs/FEED_PLAN.md v2 #2, #3, #4, #8, #9): likes. Placeholder people A (owner), B, C.
final class FeedLikesTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func converge(_ phones: [PPhone], rounds: Int = 3) async {
        for _ in 0..<rounds { for p in phones { _ = await p.sync.reconcileAll() } }
    }

    func group(_ names: [String]) async throws -> (PPhone, [PPhone], UUID) {
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        let link = JoinLink.parse(try a.sync.link(id).url)!
        var others: [PPhone] = []
        for n in names {
            clock.date = clock.date.addingTimeInterval(60)
            let p = PPhone(n, db: db, clock: clock)
            try await p.sync.requestJoin(try await p.sync.openInvite(link), habit: p.habit("Read").id)
            await converge([a], rounds: 1)
            try await a.sync.answer(id, request: "_" + n.lowercased(), yes: true)
            others.append(p)
        }
        await converge([a] + others)
        return (a, others, id)
    }

    func like(_ p: PPhone, _ id: UUID, _ item: String) async throws {
        p.sync.toggleLike(id, item: item, itemDay: p.today)
        try await p.sync.saveReactions(id)
    }

    func refresh(_ phones: [PPhone], _ id: UUID) async { for p in phones { await p.sync.readReactions(id) } }

    func reactRecords(_ user: UserID) -> [PublicBox] {
        db.records.values.map(\.box).filter { $0.creator == user && (SharedCodec.decode($0.box) as PublicEnvelope?)?.k == PublicEnvelope.react }
    }

    func testALikeAndUnlikeReachTheOthers() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await like(b, id, "item1")
        await refresh([a], id)
        XCTAssertEqual(a.sync.likers(id, item: "item1"), ["_b"])
        try await like(b, id, "item1")                               // unlike
        await refresh([a], id)
        XCTAssertTrue(a.sync.likers(id, item: "item1").isEmpty)
        XCTAssertEqual(reactRecords("_b").count, 1, "one record per person per streak")
        XCTAssertFalse(db.records.values.contains { $0.box.box.range(of: Data("item1".utf8)) != nil }, "sealed")
    }

    func testTwoPhonesOfOneAppleIDEndWithOneRecordAndNoLostLikes() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        // B's second phone (same iCloud user and keys) saved at the same moment as B's first phone: two records.
        try await like(b, id, "x")
        let k = try b.sync.streakKey(id, generation: 1)
        let other = ReactionsPayload(streakID: id.uuidString, signingKey: try b.sync.identity(id).signingPublic,
                                     likes: ["y": FeedLike(on: true, v: 1, at: Date(), itemDay: b.today)])
        let name = "00000000-race"                                   // a random name an older build wrote
        let sealed = try Box.seal(SharedCodec.encode(other), key: k.encKey, context: b.sync.reactContext(k, name: name),
                                  bucket: 4096, max: 32_000, maxPlain: 64_000)
        try await b.sync.store.save(recordName: name, tag: k.reactTag,
                                    box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.react, body: sealed)))
        XCTAssertEqual(reactRecords("_b").count, 2, "a race made two records")
        await refresh([a], id)
        XCTAssertEqual(a.sync.likers(id, item: "x"), ["_b"])
        XCTAssertEqual(a.sync.likers(id, item: "y"), ["_b"], "readers union both records")
        try await like(b, id, "z")                                   // the next save merges and keeps one
        XCTAssertEqual(reactRecords("_b").map(\.recordName), [k.reactName("_b")], "one record under the derived name; the others go")
        await refresh([a], id)
        XCTAssertEqual(Set(["x", "y", "z"].filter { a.sync.likers(id, item: $0) == ["_b"] }), ["x", "y", "z"])
    }

    func testTheCounterNotTheClockDecides() {
        let early = Date(timeIntervalSince1970: 1000), late = Date(timeIntervalSince1970: 9_000_000)
        let day = LocalDay(year: 2026, month: 12, day: 4)
        let a = ["k": FeedLike(on: true, v: 3, at: late, itemDay: day)]
        let b = ["k": FeedLike(on: false, v: 4, at: early, itemDay: day)]   // a phone with a wrong clock, but newer change
        XCTAssertEqual(FeedLike.merge(a, b)["k"]?.on, false)
        XCTAssertEqual(FeedLike.merge(b, a)["k"]?.on, false)
        let tie = ["k": FeedLike(on: true, v: 4, at: late, itemDay: day)]
        XCTAssertEqual(FeedLike.merge(tie, b)["k"]?.on, false, "an unlike wins a tie")
    }

    func testLikesAreCappedAndTheRecordFits() async throws {
        let (_, ps, id) = try await group(["B"])
        let b = ps[0]
        for i in 0..<220 { b.sync.toggleLike(id, item: "item-\(String(format: "%03d", i))-" + String(repeating: "x", count: 10), itemDay: b.today.adding(-(i % 30))) }
        try await b.sync.saveReactions(id)
        let pub = try XCTUnwrap(b.streak(id)?.pub)
        XCTAssertEqual(pub.myLikes.values.filter(\.on).count, PublicStreakSync.maxLiveLikes)
        XCTAssertLessThanOrEqual(try XCTUnwrap(reactRecords("_b").first).box.count, PublicStreakSync.reactMaxSealed + 1024)
    }

    func testForgedOutsiderBombAndRemovedLikesAreNotCounted() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        try await like(b, id, "item")
        try await like(c, id, "item")
        // C writes a second record that claims to be B's (B's signing key in the payload): it is under C's creator.
        let k = try c.sync.streakKey(id, generation: 1)
        let forged = ReactionsPayload(streakID: id.uuidString, signingKey: try b.sync.identity(id).signingPublic,
                                      likes: ["other": FeedLike(on: true, v: 9, at: Date(), itemDay: c.today)])
        let sealed = try Box.seal(SharedCodec.encode(forged), key: k.encKey, context: c.sync.reactContext(k, name: "forged"),
                                  bucket: 4096, max: 32_000, maxPlain: 64_000)
        try await c.sync.store.save(recordName: "forged", tag: k.reactTag,
                                    box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.react, body: sealed)))
        // C also writes a zlib bomb under the same tag: skipped, C's real record still counts.
        var bomb = Data(); withUnsafeBytes(of: UInt32(50_000_000).bigEndian) { bomb.append(contentsOf: $0) }
        bomb.append(try (Data(count: 50_000_000) as NSData).compressed(using: .zlib) as Data)
        let bombSealed = try ChaChaPoly.seal(try Box.pad(bomb, bucket: 4096), using: k.encKey,
                                             authenticating: c.sync.reactContext(k, name: "bomb").aad).combined
        try await c.sync.store.save(recordName: "bomb", tag: k.reactTag,
                                    box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.react, body: bombSealed)))
        await refresh([a], id)
        XCTAssertEqual(a.sync.likers(id, item: "item"), ["_b", "_c"])
        XCTAssertTrue(a.sync.likers(id, item: "other").isEmpty, "a record with someone else's key is ignored")

        a.data.hiddenPhotoCreators = ["_b"]
        XCTAssertEqual(a.sync.likers(id, item: "item"), ["_c"], "a hidden person's likes are not counted")
        a.data.hiddenPhotoCreators = []
        try await a.sync.remove(id, user: "_c")
        XCTAssertEqual(a.sync.likers(id, item: "item"), ["_b"], "a removed person's likes stop at once")
    }

    func testAKeyChangeMovesMyRecordAndKeepsLikes() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let b = ps[0]
        try await like(b, id, "item")
        let oldName = try XCTUnwrap(b.streak(id)?.pub?.reactRecordName)
        try await a.sync.remove(id, user: "_c")
        await converge([a, b])
        XCTAssertEqual(b.streak(id)?.pub?.reactGen, 2)
        XCTAssertNil(db.records[oldName], "the old-key record is deleted")
        await refresh([a], id)
        XCTAssertEqual(a.sync.likers(id, item: "item"), ["_b"])
    }

    func testAFailedSaveStaysPending() async throws {
        let (_, ps, id) = try await group(["B"])
        let b = ps[0]
        b.sync.toggleLike(id, item: "item", itemDay: b.today)
        db.failNext = .rateLimited
        do { try await b.sync.saveReactions(id); XCTFail("should fail") } catch {}
        XCTAssertEqual(b.streak(id)?.pub?.reactPending, true)
        XCTAssertEqual(b.streak(id)?.pub?.myLikes["item"]?.on, true, "shown at once, kept")
        await converge([b], rounds: 1)                              // the next sync sends it
        XCTAssertEqual(b.streak(id)?.pub?.reactPending, false)
        XCTAssertEqual(reactRecords("_b").count, 1)
    }

    func testLeavingDeletesMyReactionsRecord() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await like(b, id, "item")
        try await b.sync.leave(id)
        await converge([a, b])
        XCTAssertTrue(reactRecords("_b").isEmpty)
    }
}
