import XCTest
@testable import FunStreak

/// Quality re-check at build 132: R1 (notification flood), R2 (old-name throttle), R3 (unsubscribe), R5 (bell count).
final class Recheck132Tests: XCTestCase {
    // MARK: R1, R5: the notification plan and the bell

    let s1 = UUID()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let day = LocalDay(year: 2026, month: 12, day: 7)
    let english = ActivityNotifier.Text(tr: { L10n.string($0, language: .en) })

    func event(_ id: String, _ kind: ActivityEvent.Kind, at: Double) -> ActivityEvent {
        ActivityEvent(id: id, kind: kind, streakID: s1, item: "m1", userID: "_sam", name: "Sam", text: kind == .like ? nil : "Hi",
                      at: t0.addingTimeInterval(at), streakName: "Read", ownerName: "Me")
    }
    func plan(_ e: [ActivityEvent], _ st: inout ActivityNotifier.State, at: Double, commentsRead: Bool) -> [ActivityNote] {
        ActivityNotifier.plan(events: e, state: &st, now: t0.addingTimeInterval(at), enabled: true, appActive: false,
                              commentsRead: commentsRead, text: english)
    }

    /// Old comments are not loaded after a cold start; a like is. Once the comments load they must not all be "new".
    func testOldCommentsAreNotAnnouncedAfterAColdStart() {
        var st = ActivityNotifier.State()
        let oldComments = (0..<5).map { event("comment|\($0)", .comment, at: Double($0)) }
        _ = plan(oldComments, &st, at: 100, commentsRead: true)                  // earlier launch: baseline holds them
        // Cold start: the comments are gone from memory; one fresh like arrives.
        let like = event("like|1", .like, at: 500)
        XCTAssertEqual(plan([like], &st, at: 600, commentsRead: false).count, 1)
        // The comments load: none of the old five is announced, and none of them was forgotten.
        XCTAssertTrue(plan(oldComments + [like], &st, at: 700, commentsRead: true).isEmpty)
    }

    func testCommentsAreNotDecidedBeforeTheyAreRead() {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0, commentsRead: true)
        let c = event("comment|new", .comment, at: 50)
        XCTAssertTrue(plan([c], &st, at: 100, commentsRead: false).isEmpty, "not read yet: wait")
        XCTAssertEqual(plan([c], &st, at: 200, commentsRead: true).count, 1, "a real new comment is announced once read")
    }

    func testTheFirstRunBaselineWaitsForTheComments() {
        var st = ActivityNotifier.State()
        XCTAssertTrue(plan([event("like|1", .like, at: 1)], &st, at: 10, commentsRead: false).isEmpty)
        XCTAssertNil(st.startedAt, "no baseline from a half-loaded list")
        let c = event("comment|1", .comment, at: 2)
        XCTAssertTrue(plan([event("like|1", .like, at: 1), c], &st, at: 20, commentsRead: true).isEmpty)
        XCTAssertNotNil(st.notified["comment|1"], "the old comment is in the baseline")
    }

    func testIdsAreKeptByAgeNotByPresence() {
        var st = ActivityNotifier.State()
        _ = plan([event("comment|1", .comment, at: 0)], &st, at: 0, commentsRead: true)
        _ = plan([], &st, at: 86_400, commentsRead: true)                          // the comment is not in the list today
        XCTAssertNotNil(st.notified["comment|1"])
        _ = plan([], &st, at: 36 * 86_400, commentsRead: true)
        XCTAssertNil(st.notified["comment|1"], "gone after 35 days")
    }

    func testTheSavedStateOfTheFirstFormatStillLoads() throws {
        let old = Data(#"{"notified":["a","b"],"lastPostedAt":{},"startedAt":0}"#.utf8)
        let st = try JSONDecoder().decode(ActivityNotifier.State.self, from: old)
        XCTAssertEqual(Set(st.notified.keys), ["a", "b"])
        XCTAssertNotNil(st.startedAt)
        let again = try JSONDecoder().decode(ActivityNotifier.State.self, from: JSONEncoder().encode(st))
        XCTAssertEqual(again, st)
    }

    func testFirstLaunchMarksExistingEventsReadAndFutureTimesAreClamped() {
        XCTAssertEqual(ActivityBuilder.initialSeen(stored: nil, now: t0), t0)
        XCTAssertEqual(ActivityBuilder.initialSeen(stored: t0.addingTimeInterval(-5), now: t0), t0.addingTimeInterval(-5))
        // A like dated a year ahead (a phone with its clock wrong) counts as "now", so opening the bell clears it.
        var input = ActivityBuilder.Input(me: [s1: "_me"],
                                          posts: [ActivityPost(item: "m1", streakID: s1, ownerID: "_me", ownerName: "Me", isMine: true)],
                                          likes: [s1: ["_sam": ["m1": FeedLike(on: true, v: 1, at: t0.addingTimeInterval(365 * 86_400), itemDay: day)]]],
                                          comments: [s1: [:]], names: [s1: ["_sam": "Sam"]], streakNames: [s1: "Read"],
                                          approved: [s1: ["_me", "_sam"]], hidden: [])
        input.now = t0
        let events = ActivityBuilder.events(input)
        XCTAssertEqual(events.first?.at, t0)
        XCTAssertEqual(ActivityBuilder.unread(events, since: t0), 0)
    }

    // MARK: R2, R3: sync

    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    /// A owns the streak; B joins and behaves like an older build (random record names).
    func twoPhones() async throws -> (PPhone, PPhone, UUID) {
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
        clock.date = clock.date.addingTimeInterval(60)
        let b = PPhone("B", db: db, clock: clock)
        for kind in ["member", "react", "comment"] { b.sync.byName.derivedDenied.insert("\(id.uuidString)|_b|\(kind)") }
        try await b.sync.requestJoin(try await b.sync.openInvite(link), habit: b.habit("Read").id)
        _ = await a.sync.reconcileAll()
        try await a.sync.answer(id, request: "_b", yes: true)
        for _ in 0..<3 { _ = await a.sync.reconcileAll(); _ = await b.sync.reconcileAll() }
        return (a, b, id)
    }

    func testAPullSkipsTheTenMinuteLimitForOldBuildPeople() async throws {
        let (a, b, id) = try await twoPhones()
        clock.date = clock.date.addingTimeInterval(30)
        await a.sync.readReactions(id)                                   // B has not liked yet: asked, nothing found
        b.sync.toggleLike(id, item: "item", itemDay: b.today)
        try await b.sync.saveReactions(id)
        clock.date = clock.date.addingTimeInterval(30)
        await a.sync.readReactions(id)
        XCTAssertTrue(a.sync.likers(id, item: "item").isEmpty, "the poller waits up to 10 minutes for an old-build person")
        a.sync.skipMissingLimit = true                                   // what a pull, a push or opening the Feed sets
        await a.sync.readReactions(id)
        XCTAssertEqual(a.sync.likers(id, item: "item"), ["_b"])
    }

    func testLeavingAndDeletingEverythingDropAllFourSubscriptions() async throws {
        let (a, b, id) = try await twoPhones()
        let k = try b.sync.streakKey(id, generation: 1)
        let tags: Set<String> = [k.tag, k.reactTag, k.commentTag, k.photoTag]
        XCTAssertTrue(tags.isSubset(of: db.subscriptions["_b"] ?? []), "B listens to all four while it is in")
        try await b.sync.leave(id)
        for _ in 0..<3 { _ = await a.sync.reconcileAll(); _ = await b.sync.reconcileAll() }       // the leaving phone finishes its clean-up
        XCTAssertNil(b.streak(id))
        XCTAssertTrue(tags.isDisjoint(with: db.subscriptions["_b"] ?? []), "left: no wake-ups for this streak")
        // Delete all my shared data, for the owner (A stays in the streak as an unshared copy).
        XCTAssertTrue(tags.isSubset(of: db.subscriptions["_a"] ?? []))
        try await a.sync.deleteAllMyData()
        XCTAssertTrue(tags.isDisjoint(with: db.subscriptions["_a"] ?? []))
    }
}
