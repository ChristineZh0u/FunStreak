import CryptoKit
import XCTest
@testable import FunStreak

/// Feed comments (docs/FEED_COMMENTS_PLAN.md). Placeholder people A (owner), B, C.
final class FeedCommentsTests: XCTestCase {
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

    /// B (or anyone) writes and sends one comment; the clock moves past the 5 second gap first.
    @discardableResult
    func say(_ p: PPhone, _ id: UUID, _ item: String, _ text: String) async throws -> String {
        clock.date = clock.date.addingTimeInterval(6)
        let cid = try p.sync.addComment(id, item: item, itemDay: p.today, text: text)
        try await p.sync.saveComments(id)
        return cid
    }

    func refresh(_ phones: [PPhone], _ id: UUID) async { for p in phones { await p.sync.readComments(id) } }

    func commentRecords(_ user: UserID) -> [PublicBox] {
        db.records.values.map(\.box).filter { $0.creator == user && (SharedCodec.decode($0.box) as PublicEnvelope?)?.k == PublicEnvelope.comment }
    }

    func testACommentReachesTheOthersSealedAndADeleteTakesItBack() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        let cid = try await say(b, id, "item1", "Well done!")
        await refresh([a], id)
        XCTAssertEqual(a.sync.comments(id, item: "item1").map(\.text), ["Well done!"])
        XCTAssertEqual(a.sync.comments(id, item: "item1").first?.userID, "_b")
        XCTAssertEqual(commentRecords("_b").count, 1, "one record per person per streak")
        XCTAssertFalse(db.records.values.contains { $0.box.box.range(of: Data("Well done".utf8)) != nil }, "sealed")
        b.sync.removeComment(id, comment: cid)
        try await b.sync.saveComments(id)
        await refresh([a], id)
        XCTAssertTrue(a.sync.comments(id, item: "item1").isEmpty, "a tombstone takes it back")
        XCTAssertTrue(b.sync.comments(id, item: "item1").isEmpty)
    }

    func testTextIsOneLineAtMost200CharactersAnd600Bytes() throws {
        XCTAssertNil(PublicStreakSync.cleanComment("   \n  "))
        XCTAssertEqual(PublicStreakSync.cleanComment("a\nb"), "a b")
        XCTAssertEqual(PublicStreakSync.cleanComment(String(repeating: "a", count: 300))?.count, 200)
        let zh = try XCTUnwrap(PublicStreakSync.cleanComment(String(repeating: "好", count: 300)))
        XCTAssertEqual(zh.count, 200); XCTAssertEqual(zh.utf8.count, 600)
        let emoji = try XCTUnwrap(PublicStreakSync.cleanComment(String(repeating: "😀", count: 300)))
        XCTAssertLessThanOrEqual(emoji.utf8.count, 600); XCTAssertEqual(emoji.count, 150)
        let family = try XCTUnwrap(PublicStreakSync.cleanComment(String(repeating: "👨‍👩‍👧‍👦", count: 100)))
        XCTAssertLessThanOrEqual(family.utf8.count, 600, "a long grapheme cluster cannot blow the byte cap")
        XCTAssertFalse(try XCTUnwrap(PublicStreakSync.cleanComment("hi\u{202E}there")).contains("\u{202E}"), "bidi control stripped")
    }

    func testRateLimitsAndFiveCommentsAnItem() async throws {
        let (_, ps, id) = try await group(["B"])
        let b = ps[0]
        XCTAssertThrowsError(try b.sync.addComment(id, item: "i", itemDay: b.today, text: " ")) { XCTAssertEqual($0 as? CommentError, .empty) }
        try b.sync.addComment(id, item: "i", itemDay: b.today, text: "one")
        XCTAssertThrowsError(try b.sync.addComment(id, item: "i", itemDay: b.today, text: "two")) { XCTAssertEqual($0 as? CommentError, .tooFast) }
        for n in 2...5 {
            clock.date = clock.date.addingTimeInterval(6)
            try b.sync.addComment(id, item: "i", itemDay: b.today, text: "c\(n)")
        }
        clock.date = clock.date.addingTimeInterval(6)
        XCTAssertThrowsError(try b.sync.addComment(id, item: "i", itemDay: b.today, text: "six")) { XCTAssertEqual($0 as? CommentError, .itemLimit) }
        // 20 a day: spread over items, 5 per item
        for n in 0..<15 {
            clock.date = clock.date.addingTimeInterval(6)
            try b.sync.addComment(id, item: "j\(n / 5)", itemDay: b.today, text: "x\(n)")
        }
        clock.date = clock.date.addingTimeInterval(6)
        XCTAssertThrowsError(try b.sync.addComment(id, item: "k", itemDay: b.today, text: "too many")) { XCTAssertEqual($0 as? CommentError, .dayLimit) }
    }

    func testTwoPhonesMergeAndATombstoneWins() {
        let day = LocalDay(year: 2026, month: 12, day: 1)
        let c = FeedComment(item: "i", text: "hello", at: Date(), itemDay: day)
        var t = c; t.deleted = true; t.text = nil
        XCTAssertTrue(FeedComment.merge(["1": c], ["1": t])["1"]?.deleted ?? false)
        XCTAssertTrue(FeedComment.merge(["1": t], ["1": c])["1"]?.deleted ?? false)
        XCTAssertEqual(FeedComment.merge(["1": c], ["2": c]).count, 2)
    }

    func testTheNewest100StayByAFixedRuleAndTombstonesExpire() {
        let today = LocalDay(year: 2026, month: 12, day: 1)
        var all: [String: FeedComment] = [:]
        for i in 0..<130 { all[String(format: "id%03d", i)] = FeedComment(item: "i", text: "t", at: Date(), itemDay: today.adding(-(i % 25))) }
        let kept = PublicStreakSync.pruneComments(all, today: today)
        XCTAssertEqual(kept.count, PublicStreakSync.maxLiveComments)
        XCTAssertEqual(kept, PublicStreakSync.pruneComments(kept, today: today), "pruning twice changes nothing")
        // another phone that still holds a dropped one: union then prune gives the same set, nothing comes back
        let dropped = all.filter { kept[$0.key] == nil }
        XCTAssertEqual(PublicStreakSync.pruneComments(FeedComment.merge(kept, dropped), today: today), kept)
        var old = FeedComment(item: "i", text: nil, at: Date(), itemDay: today.adding(-40)); old.deleted = true
        var fresh = old; fresh.itemDay = today.adding(-3)
        let tomb = PublicStreakSync.pruneComments(["old": old, "fresh": fresh], today: today)
        XCTAssertNil(tomb["old"], "a tombstone of an item older than 35 days goes")
        XCTAssertNotNil(tomb["fresh"])
        var many: [String: FeedComment] = [:]
        for i in 0..<400 { var d = old; d.itemDay = today.adding(-(i % 30)); many[String(format: "t%03d", i)] = d }
        XCTAssertLessThanOrEqual(PublicStreakSync.pruneComments(many, today: today).count, PublicStreakSync.maxCommentEntries)
    }

    func testForgedBombOversizedAndOutsiderRecordsAreIgnored() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        try await say(b, id, "item", "from B")
        try await say(c, id, "item", "from C")
        let k = try c.sync.streakKey(id, generation: 1)
        // C writes a record that carries B's signing key: refused (key does not match C).
        let forged = CommentsPayload(streakID: id.uuidString, signingKey: try b.sync.identity(id).signingPublic,
                                     comments: ["f": FeedComment(item: "item", text: "forged", at: Date(), itemDay: c.today)])
        let sealed = try Box.seal(SharedCodec.encode(forged), key: k.encKey, context: c.sync.commentContext(k, name: "forged"),
                                  bucket: 4096, max: PublicStreakSync.commentMaxSealed, maxPlain: PublicStreakSync.commentMaxPlain)
        try await c.sync.store.save(recordName: "forged", tag: k.commentTag,
                                    box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.comment, body: sealed)))
        // And a zlib bomb under the same tag.
        var bomb = Data(); withUnsafeBytes(of: UInt32(50_000_000).bigEndian) { bomb.append(contentsOf: $0) }
        bomb.append(try (Data(count: 50_000_000) as NSData).compressed(using: .zlib) as Data)
        let bombSealed = try ChaChaPoly.seal(try Box.pad(bomb, bucket: 4096), using: k.encKey,
                                             authenticating: c.sync.commentContext(k, name: "bomb").aad).combined
        try await c.sync.store.save(recordName: "bomb", tag: k.commentTag,
                                    box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.comment, body: bombSealed)))
        await refresh([a], id)
        XCTAssertEqual(Set(a.sync.comments(id, item: "item").map(\.text)), ["from B", "from C"])
        // A record of C's that holds an over-long text and a far future day: those comments are dropped alone.
        let bad = CommentsPayload(streakID: id.uuidString, signingKey: try c.sync.identity(id).signingPublic, comments: [
            "long": FeedComment(item: "item", text: String(repeating: "x", count: 5_000), at: Date(), itemDay: c.today),
            "future": FeedComment(item: "item", text: "from the future", at: Date(), itemDay: c.today.adding(30)),
            "ok": FeedComment(item: "item", text: "fine", at: Date(), itemDay: c.today)])
        let name = c.streak(id)?.pub?.commentRecordName ?? ""
        let sealedBad = try Box.seal(SharedCodec.encode(bad), key: k.encKey, context: c.sync.commentContext(k, name: name),
                                     bucket: 4096, max: PublicStreakSync.commentMaxSealed, maxPlain: PublicStreakSync.commentMaxPlain)
        try await c.sync.store.save(recordName: name, tag: k.commentTag,
                                    box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.comment, body: sealedBad)))
        await refresh([a], id)
        let texts = Set(a.sync.comments(id, item: "item").map(\.text))
        XCTAssertTrue(texts.contains("fine"))
        XCTAssertFalse(texts.contains("from the future"))
        XCTAssertFalse(texts.contains { $0.count > 200 }, "an over-long text is cut to the rule, never shown longer")
    }

    func testHiddenAndRemovedPeopleShowNothing() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        try await say(b, id, "item", "from B")
        try await say(c, id, "item", "from C")
        await refresh([a], id)
        a.data.hiddenPhotoCreators = ["_b"]
        XCTAssertEqual(a.sync.comments(id, item: "item").map(\.text), ["from C"], "hidden people are not shown")
        a.data.hiddenPhotoCreators = []
        try await a.sync.remove(id, user: "_c")
        XCTAssertEqual(a.sync.comments(id, item: "item").map(\.text), ["from B"], "a removed person's comments stop at once")
    }

    func testAKeyChangeMovesMyRecordAndKeepsComments() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let b = ps[0]
        try await say(b, id, "item", "keep me")
        let oldName = try XCTUnwrap(b.streak(id)?.pub?.commentRecordName)
        try await a.sync.remove(id, user: "_c")
        await converge([a, b])
        XCTAssertEqual(b.streak(id)?.pub?.commentGen, 2)
        XCTAssertNil(db.records[oldName], "the old-key record is deleted")
        await refresh([a], id)
        XCTAssertEqual(a.sync.comments(id, item: "item").map(\.text), ["keep me"])
    }

    func testAFailedSaveStaysPendingAndGoesOutOnTheNextSync() async throws {
        let (_, ps, id) = try await group(["B"])
        let b = ps[0]
        clock.date = clock.date.addingTimeInterval(6)
        try b.sync.addComment(id, item: "item", itemDay: b.today, text: "later")
        db.failNext = .rateLimited
        do { try await b.sync.saveComments(id); XCTFail("should fail") } catch {}
        XCTAssertEqual(b.streak(id)?.pub?.commentPending, true)
        XCTAssertEqual(b.sync.comments(id, item: "item").first?.pending, true, "shown at once, marked not sent")
        await converge([b], rounds: 1)
        XCTAssertEqual(b.streak(id)?.pub?.commentPending, false)
        XCTAssertEqual(commentRecords("_b").count, 1)
    }

    func testLikesAndCommentsDoNotTouchEachOthersRecords() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await say(b, id, "item", "hello")
        b.sync.toggleLike(id, item: "item", itemDay: b.today)
        try await b.sync.saveReactions(id)                           // what an older build does on its own
        XCTAssertEqual(commentRecords("_b").count, 1, "a likes save never deletes the comments record")
        await refresh([a], id)
        XCTAssertEqual(a.sync.comments(id, item: "item").map(\.text), ["hello"])
    }

    func testLeavingAndEndingDeleteMyCommentsRecord() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await say(a, id, "item", "owner says hi")
        try await say(b, id, "item", "member says hi")
        XCTAssertEqual(commentRecords("_a").count, 1)
        try await a.sync.end(id)
        XCTAssertTrue(commentRecords("_a").isEmpty, "the owner's record goes when the group ends")
        await converge([a, b])
        XCTAssertTrue(commentRecords("_b").isEmpty, "the member's record goes when B reads the end hub")
    }
}
