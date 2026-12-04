import XCTest
@testable import FunStreak

/// Plan B P4: leave, end, remove, hand-off, takeover, dead records, delete all my data. Fake public DB.
final class PublicStreakLeavingTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func converge(_ phones: [PPhone], rounds: Int = 4) async {
        for _ in 0..<rounds { for p in phones { for (id, e) in await p.sync.reconcileAll() { XCTFail("\(p.user) \(id): \(e)") } } }
    }

    /// A owns "Read Together"; B and then C join (B is older, so B is the successor).
    func group(_ names: [String] = ["B", "C"]) async throws -> (PPhone, [PPhone], UUID) {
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

    private func myRecords(_ user: UserID) -> [String] { db.records.values.filter { $0.box.creator == user }.map(\.box.recordName) }

    func testAMemberLeavesTheOwnerMarksThemLeftAndTheirRecordsGo() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.leave(id)
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .leaving)
        await converge([a, b])
        XCTAssertNil(b.streak(id), "gone from B's phone")
        XCTAssertTrue(myRecords("_b").isEmpty, "B deleted its own records")
        XCTAssertTrue(b.keys.accounts(prefix: "").isEmpty, "and its keys")
        XCTAssertEqual(a.streak(id)?.pub?.roster.first { $0.userID == "_b" }?.state, .left)
        XCTAssertNotNil(a.streak(id)?.members.first { $0.userID == "_b" }?.leftDay, "B's past days stay B's on A's phone")
        XCTAssertFalse(b.data.habits.isEmpty, "B's own habit stays")
    }

    func testALeaverWhoseOwnerNeverAnswersCleansUpAfter30Days() async throws {
        let (_, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.leave(id)
        await converge([b])
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .leaving, "A has not read the tombstone yet")
        clock.advance(days: 31)
        await converge([b])
        XCTAssertNil(b.streak(id))
        XCTAssertTrue(myRecords("_b").isEmpty)
    }

    func testTheOwnerEndsEveryoneKeepsAReadOnlyCopy() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await a.sync.end(id)
        await converge([a, b])
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .ended)
        XCTAssertNotNil(b.streak(id)?.endedDay)
        XCTAssertTrue(myRecords("_b").isEmpty, "B's records are dead and deleted")
        XCTAssertTrue(b.keys.accounts(prefix: "").isEmpty)
        XCTAssertFalse(myRecords("_a").isEmpty, "A keeps the ended hub 30 days for late phones")
        clock.advance(days: 31)
        await converge([a])
        XCTAssertTrue(myRecords("_a").isEmpty)
        XCTAssertNotNil(a.streak(id), "A keeps a read-only copy too")
        XCTAssertNil(a.streak(id)?.pub)
    }

    func testTheOwnerRemovesSomeone() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        try await a.sync.remove(id, user: "_c")
        await converge([a, b, c])
        XCTAssertEqual(c.streak(id)?.pub?.joinState, .removed)
        XCTAssertNotNil(c.streak(id), "C keeps a read-only copy")
        XCTAssertTrue(myRecords("_c").isEmpty, "C deleted its own records")
        XCTAssertEqual(b.streak(id)?.pub?.roster.first { $0.userID == "_c" }?.state, .removed)
        XCTAssertNotNil(b.streak(id)?.members.first { $0.userID == "_c" }?.leftDay, "C stops counting on B's phone")
    }

    func testTheOwnerLeavesAndTheOldestMemberTakesOver() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        try await a.sync.leave(id)
        await converge([a, b, c])
        XCTAssertTrue(b.streak(id)?.pub?.isOwner == true, "B, the oldest member, is the owner now")
        XCTAssertEqual(c.streak(id)?.pub?.ownerUserID, "_b", "C follows the signed hand-off")
        XCTAssertNil(a.streak(id), "A is gone")
        XCTAssertTrue(myRecords("_a").isEmpty, "A deleted its old hub after B's hub was there")
        XCTAssertEqual(c.streak(id)?.pub?.roster.first { $0.userID == "_a" }?.state, .left)
        // B can still answer new requests with a new link.
        let d = PPhone("D", db: db, clock: clock)
        let pending = try await d.sync.openInvite(JoinLink.parse(try b.sync.link(id).url)!)
        XCTAssertEqual(pending.ownerUserID, "_b")
    }

    func testAFormerOwnerCannotRewriteTheGroupAfterTheHandOff() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        let k = try a.sync.streakKey(id, generation: 1)
        let oldIdentity = try a.sync.identity(id)
        try await a.sync.leave(id)
        await converge([a, b, c])
        // A comes back with a copy of the old keys and signs a newer hub that puts A back as the only member.
        let hub = HubPayload(streakID: id.uuidString, goal: SharedRecordRules.payload(c.streak(id)!, owner: "_a"),
                             roster: [], periods: .init(streakID: id.uuidString, runs: []))
        let sealed = try Box.seal(SharedCodec.encode(hub), key: k.encKey,
                                  context: BoxContext(tag: k.tag, recordName: "rewrite", kind: PublicEnvelope.hub, generation: 1, epoch: 50))
        let env = try SignedEnvelope.sign(sealed: sealed, tag: k.tag, generation: 1, epoch: 50, by: oldIdentity)
        try await db.store(for: "_a").save(recordName: "rewrite", tag: k.tag,
                                            box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.hub, body: try env.encoded())))
        await converge([b, c])
        XCTAssertEqual(c.streak(id)?.pub?.ownerUserID, "_b")
        XCTAssertGreaterThanOrEqual(c.streak(id)?.pub?.roster.count ?? 0, 3, "the rewrite is ignored")
    }

    func testAQuietOwnerIsTakenOverAfter30Days() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        _ = a                                           // A stops opening the app
        clock.advance(days: 31)
        await converge([b, c])
        XCTAssertTrue(b.streak(id)?.pub?.isOwner == true)
        XCTAssertEqual(c.streak(id)?.pub?.ownerUserID, "_b")
        XCTAssertEqual(c.streak(id)?.pub?.roster.first { $0.userID == "_a" }?.state, .left)
    }

    func testOnlyTheDeterministicSuccessorCanTakeOver() async throws {
        let (_, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        clock.advance(days: 31)
        // C (not the successor) tries first.
        try await c.sync.takeOver(id, previousOwner: "_a")
        let cHubEpoch = c.streak(id)?.pub?.epoch ?? 0
        await converge([b], rounds: 2)
        XCTAssertTrue(b.streak(id)?.pub?.isOwner == true, "B takes over, not C")
        XCTAssertNotEqual(b.streak(id)?.pub?.ownerUserID, "_c")
        _ = cHubEpoch
    }

    func testDeleteAllMyDataRemovesEveryRecordIMadeAndAllKeys() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.deleteAllMyData()
        XCTAssertTrue(myRecords("_b").isEmpty)
        XCTAssertTrue(b.keys.accounts(prefix: "").isEmpty)
        XCTAssertFalse(b.data.habits.isEmpty, "B's habits stay")
        // The owner too: hands over first, then everything A made is gone, and B takes over.
        let (a2, ps2, id2) = try await group(["E"])
        try await a2.sync.deleteAllMyData()
        XCTAssertTrue(myRecords("_a").isEmpty)
        await converge(ps2)
        clock.date = clock.date.addingTimeInterval(25 * 3600)    // the hub is gone: the successor waits 24 h (code review #5)
        await converge(ps2)
        XCTAssertTrue(ps2[0].streak(id2)?.pub?.isOwner == true)
        _ = (a, id)
    }

    func testARequestRecordIsDeletedOnceAnswered() async throws {
        let (_, ps, _) = try await group(["B"])
        XCTAssertEqual(myRecords("_b").count, 1, "only B's member record is left; the request is gone")
        _ = ps
    }
}
