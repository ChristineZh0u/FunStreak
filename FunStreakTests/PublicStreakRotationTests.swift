import XCTest
@testable import FunStreak

/// Plan B P6: a new streak key after someone is taken out, phones that were offline walking forward, and the invite
/// link reset. Placeholder people A (owner), B, C, D on the fake public DB.
final class PublicStreakRotationTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func converge(_ phones: [PPhone], rounds: Int = 4) async {
        for _ in 0..<rounds { for p in phones { for (id, e) in await p.sync.reconcileAll() { XCTFail("\(p.user) \(id): \(e)") } } }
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

    private func hubs(by user: UserID) -> [PublicBox] {
        db.records.values.map(\.box).filter { $0.creator == user && (SharedCodec.decode($0.box) as PublicEnvelope?)?.k == PublicEnvelope.hub }
    }

    private func sees(_ p: PPhone, resultsOf user: UserID, _ id: UUID) -> Bool {
        guard let mid = p.streak(id)?.members.first(where: { $0.userID == user && $0.leftDay == nil })?.memberID else { return false }
        return p.data.results.contains { $0.memberID == mid && $0.day == p.today }
    }

    func testRemovingSomeoneGivesEveryoneElseANewKeyTheRemovedPersonCannotOpen() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        let oldKey = try c.sync.streakKey(id, generation: 1)
        let cIdent = try c.sync.identity(id)
        try await a.sync.remove(id, user: "_c")
        await converge([a, b, c])

        XCTAssertEqual(a.streak(id)?.pub?.generation, 2)
        XCTAssertEqual(b.streak(id)?.pub?.generation, 2, "B moved to the new key")
        XCTAssertEqual(c.streak(id)?.pub?.joinState, .removed)
        XCTAssertNotNil(b.keys.get(KeyAccount.streakKey(id, generation: 1)), "B keeps the old key for photos (key chain, P9)")

        // C still holds the old key: the last old hub opens, but no wrap of the next key opens with C's key.
        let lastOld = try XCTUnwrap(db.records.values.map(\.box).first { $0.tag == oldKey.tag && $0.creator == "_a"
            && (SharedCodec.decode($0.box) as PublicEnvelope?)?.k == PublicEnvelope.hub })
        let env = try SignedEnvelope.decode(XCTUnwrap(SharedCodec.decode(lastOld.box) as PublicEnvelope?).body)
        let hub = try XCTUnwrap(c.sync.openHub((env, lastOld), key: oldKey, id: id))
        XCTAssertEqual(hub.nextGeneration, 2)
        XCTAssertEqual(hub.roster.first { $0.userID == "_c" }?.state, .removed)
        XCTAssertNil(hub.nextWraps[PublicStreakSync.keyID(cIdent.signingPublic)])
        for w in hub.nextWraps.values { XCTAssertThrowsError(try SealedToKey.unwrap(w, with: cIdent.agreement, streak: id)) }

        let newKey = try a.sync.streakKey(id, generation: 2)
        XCTAssertNotEqual(newKey.raw, oldKey.raw)
        XCTAssertFalse(db.records.values.contains { $0.box.tag == oldKey.tag && $0.box.creator == "_b" }, "B's record moved to the new tag")

        // Life goes on under the new key.
        b.checkIn(b.data.habits[0])
        await converge([a, b])
        XCTAssertTrue(sees(a, resultsOf: "_b", id))
    }

    func testAPhoneOfflineOverTwoRotationsWalksForward() async throws {
        let (a, ps, id) = try await group(["B", "C", "D"])
        let (b, c, d) = (ps[0], ps[1], ps[2])
        try await a.sync.remove(id, user: "_c")
        await converge([a, c, d])
        XCTAssertEqual(d.streak(id)?.pub?.generation, 2)
        try await a.sync.remove(id, user: "_d")
        await converge([a, d])
        XCTAssertEqual(d.streak(id)?.pub?.joinState, .removed)

        XCTAssertEqual(b.streak(id)?.pub?.generation, 1, "B was offline")
        await converge([b])
        XCTAssertEqual(b.streak(id)?.pub?.generation, 3)
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .joined)
        XCTAssertEqual(Set(b.streak(id)?.pub?.roster.filter { $0.state == .removed }.map(\.userID) ?? []), ["_c", "_d"])
        b.checkIn(b.data.habits[0])
        await converge([a, b])
        XCTAssertTrue(sees(a, resultsOf: "_b", id))
    }

    func testTheOwnerKeepsOnlyTheLastThreeHubs() async throws {
        let (a, ps, id) = try await group(["B"])
        for _ in 0..<4 { try await a.sync.rotate(id) }
        XCTAssertEqual(a.streak(id)?.pub?.generation, 5)
        XCTAssertEqual(hubs(by: "_a").count, 5, "closed hubs stay 30 days, so a phone 4 behind can still walk")
        await converge([a, ps[0]])
        XCTAssertEqual(ps[0].streak(id)?.pub?.generation, 5)
        XCTAssertEqual(ps[0].streak(id)?.pub?.ownerUserID, "_a", "no takeover on the way")
        clock.advance(days: 31)
        await converge([a])
        XCTAssertEqual(hubs(by: "_a").count, PublicStreakSync.hubsKept, "then only the last 3")
    }

    /// The rotation is three saves (last old hub, new hub, invite). One fails partway; a retry finishes cleanly:
    /// same key, one hub per generation, and B (who already moved after the first try) is not stranded.
    func testARotationThatFailsPartwayFinishesCleanlyOnRetry() async throws {
        // Calls: 0 epoch check, 1 new hub, 2 epoch check, 3 last old hub, 4 invite. Fail the new hub, the old hub, the invite.
        for failing in [1, 3, 4] {
            db = InMemoryPublicDB(now: { self.clock.date })
            let (a, ps, id) = try await group(["B", "C"])
            let (b, c) = (ps[0], ps[1])
            db.failNext = .rateLimited
            db.failAfterCalls = failing
            do { try await a.sync.remove(id, user: "_c"); XCTFail("should fail (\(failing))") } catch {}
            XCTAssertEqual(a.streak(id)?.pub?.generation, 1, "nothing is saved locally on a failed rotation")
            await converge([b], rounds: 1)                    // B may already have read the last old hub
            let keyAfterFail = try a.sync.streakKey(id, generation: 2)

            try await a.sync.remove(id, user: "_c")
            await converge([a, b, c])
            XCTAssertEqual(try a.sync.streakKey(id, generation: 2), keyAfterFail, "the retry reuses the key")
            XCTAssertEqual(a.streak(id)?.pub?.generation, 2)
            XCTAssertNil(a.streak(id)?.pub?.nextHubName)
            XCTAssertEqual(b.streak(id)?.pub?.generation, 2)
            XCTAssertEqual(c.streak(id)?.pub?.joinState, .removed)
            XCTAssertEqual(hubs(by: "_a").count, 2, "one last old hub and one new hub, no stray copy (\(failing))")
            b.checkIn(b.data.habits[0])
            await converge([a, b])
            XCTAssertTrue(sees(a, resultsOf: "_b", id))
        }
    }

    func testAResetLinkStopsTheOldLinkAndTheNewOneWorks() async throws {
        let (a, ps, id) = try await group(["B"])
        let old = JoinLink.parse(try a.sync.link(id).url)!
        let new = try await a.sync.resetInviteLink(id)
        XCTAssertNotEqual(new.secret.joinTag, old.secret.joinTag)
        XCTAssertEqual(a.streak(id)?.pub?.requestTag, new.secret.requestTag, "requests move to the new link's request tag")
        let subs = db.alertSubscriptions["_a"] ?? []
        XCTAssertFalse(subs.contains("joinRequest:\(old.secret.requestTag)"), "the old request alert is gone")
        XCTAssertTrue(subs.contains("joinRequest:\(new.secret.requestTag)"))
        XCTAssertEqual(try a.sync.link(id), new)

        let c = PPhone("C", db: db, clock: clock)
        do { _ = try await c.sync.openInvite(old); XCTFail("the old link still works") }
        catch { XCTAssertEqual(error as? PublicSyncError, .inviteNotFound) }

        try await c.sync.requestJoin(try await c.sync.openInvite(JoinLink.parse(new.url)!), habit: c.habit("Read").id)
        await converge([a], rounds: 1)
        try await a.sync.answer(id, request: "_c", yes: true)
        await converge([a, ps[0], c])
        XCTAssertEqual(c.streak(id)?.pub?.joinState, .joined)
        XCTAssertEqual(ps[0].streak(id)?.pub?.joinState, .joined, "B is not affected")
        XCTAssertEqual(a.streak(id)?.pub?.generation, 1, "no full rotation")
    }

    func testAFailedResetKeepsTheOldLinkWorking() async throws {
        let (a, _, id) = try await group(["B"])
        let old = JoinLink.parse(try a.sync.link(id).url)!
        db.failNext = .rateLimited
        do { _ = try await a.sync.resetInviteLink(id); XCTFail("should fail") } catch {}
        XCTAssertEqual(try a.sync.link(id), old)
        let c = PPhone("C", db: db, clock: clock)
        _ = try await c.sync.openInvite(old)
    }
}
