import XCTest
@testable import FunStreak

/// A friend's check-in and their streak number arrive in one sync; a number that counts later says so; a refused join push backs off
/// and falls back to a silent one. Placeholder people A (owner), B.
final class StaleStreakTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func ownerPhone() async throws -> (PPhone, UUID) {
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        return (a, id)
    }

    func join(_ name: String, to a: PPhone, _ id: UUID) async throws -> PPhone {
        let link = JoinLink.parse(try a.sync.link(id).url)!
        clock.date = clock.date.addingTimeInterval(60)
        let p = PPhone(name, db: db, clock: clock)
        try await p.sync.requestJoin(try await p.sync.openInvite(link), habit: p.habit("Read").id)
        _ = await a.sync.reconcileAll()
        try await a.sync.answer(id, request: "_" + name.lowercased(), yes: true)
        return p
    }

    private func streaks(_ s: SharedStreak) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for m in s.members { if let u = m.userID, let f = s.feedMarks[u] { out[m.memberID] = f.cur } }
        return out
    }

    // MARK: Check-in and number in one sync

    func testAFriendsCheckInAndStreakNumberArriveInTheSameSync() async throws {
        let (a, id) = try await ownerPhone()
        let b = try await join("B", to: a, id)
        for _ in 0..<2 { _ = await a.sync.reconcileAll(); _ = await b.sync.reconcileAll() }
        let habitB = b.data.habits[0]
        b.sync.feedMarks = { _ in FeedMarks(cur: 4, best: 6, marks: []) }
        b.checkIn(habitB)
        _ = await b.sync.reconcileAll()                                    // B publishes the check-in and the number together
        XCTAssertNil(a.streak(id)?.feedMarks["_b"], "A has not synced yet")
        _ = await a.sync.reconcileAll()                                    // ONE sync on A
        let s = try XCTUnwrap(a.streak(id))
        let bm = try XCTUnwrap(s.members.first { $0.userID == "_b" })
        XCTAssertTrue(a.data.results.contains { $0.memberID == bm.memberID && $0.day == a.today && $0.status == .done }, "the check-in")
        XCTAssertEqual(s.feedMarks["_b"]?.cur, 4, "and the number, in the same sync")
        let card = TodayViewModel.sharedCard(s, a.status(id), streaks: streaks(s), now: clock.date)
        let line = try XCTUnwrap(card.lines.first { $0.id == bm.memberID })
        XCTAssertTrue(line.met); XCTAssertEqual(line.streak, 4)
        XCTAssertEqual(line.mark, .flame, "flame and number together")
        XCTAssertEqual(line.mark.text(streak: line.streak), StreakMark.showsStreakNumber ? "🔥 4" : "🔥")
    }

    // MARK: A number that counts later says so

    func testASleepNightWhoseNumberCountsAfterWakingIsLabelled() async throws {
        let (a, id) = try await ownerPhone()
        let b = try await join("B", to: a, id)
        for _ in 0..<2 { _ = await a.sync.reconcileAll(); _ = await b.sync.reconcileAll() }
        b.sync.feedMarks = { _ in var m = FeedMarks(cur: 11, best: 11, marks: []); m.pending = "sleep"; return m }
        b.checkIn(b.data.habits[0])
        _ = await b.sync.reconcileAll()
        _ = await a.sync.reconcileAll()
        let s = try XCTUnwrap(a.streak(id))
        XCTAssertEqual(s.feedMarks["_b"]?.pending, "sleep", "the reason crosses in the sealed marks, never why a night failed")
        let bm = try XCTUnwrap(s.members.first { $0.userID == "_b" })
        let pending = [bm.memberID: s.feedMarks["_b"]?.pending ?? ""]
        let card = TodayViewModel.sharedCard(s, a.status(id), streaks: streaks(s), pending: pending, now: clock.date)
        let line = try XCTUnwrap(card.lines.first { $0.id == bm.memberID })
        XCTAssertEqual(line.pending, "sleep")
        XCTAssertTrue(sharedLineA11y(line, name: "B").contains(tr("counts after waking")))
    }

    func testOldMarksWithoutTheFlagStillDecode() throws {
        let old = #"{"cur":3,"best":5,"marks":[]}"#
        let m = try JSONDecoder().decode(FeedMarks.self, from: Data(old.utf8))
        XCTAssertNil(m.pending); XCTAssertEqual(m.cur, 3)
    }

    func testAJoinerSaysWhenTheyStartCounting() {
        XCTAssertEqual(sharedLineText(.joining, unit: .day), tr("Counts from tomorrow"))
        XCTAssertEqual(sharedLineText(.joining, unit: .week), tr("Counts from next week"))
    }

    // MARK: A refused join push

    func testARefusedJoinPushBacksOffFallsBackToASilentOneAndNotifiesLocally() async throws {
        db.failSubscribe = .other("CKError 12 subscribe(joinRequest): attempting to create a subscription in a production container")
        let (a, id) = try await ownerPhone()
        final class Count { var n = 0 }
        let arrived = Count()
        a.sync.joinRequestArrived = { _ in arrived.n += 1 }
        _ = await a.sync.reconcileAll()
        let tag = try XCTUnwrap(a.streak(id)?.pub?.requestTag)
        XCTAssertTrue((db.subscriptions["_a"] ?? []).contains(tag), "a silent push on the request tag instead")
        XCTAssertNotNil(a.sync.joinPushRetryAt[id])
        let logged = DebugErrorLog.all.filter { $0.contains("subscribe(joinRequest)") }.count
        for _ in 0..<3 { _ = await a.sync.reconcileAll() }
        XCTAssertEqual(DebugErrorLog.all.filter { $0.contains("subscribe(joinRequest)") }.count, logged, "logged once, not on every sync")
        // A request arrives: still found by the sync, and the app is told once.
        let link = JoinLink.parse(try a.sync.link(id).url)!
        let b = PPhone("B", db: db, clock: clock)
        try await b.sync.requestJoin(try await b.sync.openInvite(link), habit: b.habit("Read").id)
        _ = await a.sync.reconcileAll()
        XCTAssertEqual(a.streak(id)?.pub?.requests.count, 1)
        XCTAssertEqual(arrived.n, 1)
        _ = await a.sync.reconcileAll()
        XCTAssertEqual(arrived.n, 1, "not again for the same request")
        // After the back-off window it asks again.
        clock.date = clock.date.addingTimeInterval(PublicStreakSync.joinPushBackoff + 60)
        db.failSubscribe = nil
        _ = await a.sync.reconcileAll()
        XCTAssertNil(a.sync.joinPushRetryAt[id], "the visible push works again and the back-off is cleared")
    }
}
