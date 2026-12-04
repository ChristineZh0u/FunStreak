import XCTest
@testable import FunStreak

/// Feed F1 (docs/FEED_PLAN.md v2 #5, #6, #7): derived items and milestone marks.
final class FeedItemTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let today = LocalDay(year: 2026, month: 12, day: 4)

    func marks(_ days: Set<LocalDay>) -> FeedMarks {
        FeedMarks.make(today: today) { d in
            let upTo = days.filter { $0 <= d }
            return (DayStreak.current(upTo, today: d), DayStreak.best(upTo))
        }
    }

    func run(_ from: Int, _ to: Int) -> Set<LocalDay> { Set((to...from).map { today.adding(-$0) }) }   // days ago, inclusive

    func testMilestonesAreMarkedOnTheDayTheyAreReached() {
        let m = marks(run(34, 0))                                // 35 days in a row, ending today
        XCTAssertEqual(m.marks.map(\.kind), ["m", "m"])
        XCTAssertEqual(m.marks.map(\.n), [7, 30])
        XCTAssertEqual(m.marks.map(\.day), [today.adding(-28), today.adding(-5)])
        XCTAssertEqual(m.cur, 35)
        XCTAssertFalse(m.marks.contains { $0.kind == "b" }, "the first run never claims a new best every day")
    }

    func testANewBestIsMarkedOnceWhenAnEarlierRunIsPassed() {
        let m = marks(run(29, 20).union(run(11, 0)))             // 10 days, a break, then 12 days to today
        let bests = m.marks.filter { $0.kind == "b" }
        XCTAssertEqual(bests.map(\.n), [11])
        XCTAssertEqual(bests.first?.day, today.adding(-1))
        XCTAssertEqual(m.marks.filter { $0.kind == "m" }.map(\.n), [7, 7], "7 in both runs")
    }

    func testUndoAndLateCheckInsRecomputeTheMarks() {
        var days = run(29, 0)                                    // 30 in a row: 30 reached today
        XCTAssertEqual(marks(days).marks.last?.n, 30)
        days.remove(today)                                       // undo today's check-in
        XCTAssertFalse(marks(days).marks.contains { $0.n == 30 }, "the 30 mark goes with the undo")
        var split = run(29, 16).union(run(14, 0))                // a gap 15 days ago
        XCTAssertFalse(marks(split).marks.contains { $0.n == 30 })
        split.insert(today.adding(-15))                          // a late check-in joins the two runs
        XCTAssertEqual(marks(split).marks.last?.n, 30)
        XCTAssertEqual(marks(split).marks.last?.day, today)
    }

    func testReadersDropBadMarks() {
        let m = FeedMarks(cur: 1, best: 1, marks: [.init(kind: "m", n: 8, day: today), .init(kind: "x", n: 7, day: today),
                                                   .init(kind: "m", n: 30, day: today.adding(5)), .init(kind: "b", n: 4, day: today),
                                                   .init(kind: "m", n: 200, day: today), .init(kind: "b", n: 12, day: today.adding(-40))])
        XCTAssertEqual(m.valid(today: today).map(\.n), [200])
        XCTAssertTrue(FeedMarks.isMilestone(100) && FeedMarks.isMilestone(300) && !FeedMarks.isMilestone(150) && !FeedMarks.isMilestone(99))
    }

    func testKeysDependOnUnitAndDayButNotOnPhone() {
        let s = UUID()
        let a = FeedKey.make(s, .togetherMilestone, user: nil, stint: 0, day: today, n: 7, unit: .day)
        XCTAssertEqual(a, FeedKey.make(s, .togetherMilestone, user: nil, stint: 0, day: today, n: 7, unit: .day))
        XCTAssertNotEqual(a, FeedKey.make(s, .togetherMilestone, user: nil, stint: 0, day: today, n: 7, unit: .week), "7 weeks is not 7 days")
        XCTAssertNotEqual(a, FeedKey.make(s, .togetherMilestone, user: nil, stint: 0, day: today.adding(-1), n: 7, unit: .day))
        XCTAssertEqual(a.count, 16)
    }

    // MARK: Builder on two phones

    func testTwoPhonesInDifferentTimeZonesDeriveTheSameItems() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let db = InMemoryPublicDB(now: { clock.date })
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        let b = PPhone("B", db: db, clock: clock)
        let readB = b.habit("Read")
        try await b.sync.requestJoin(try await b.sync.openInvite(JoinLink.parse(try a.sync.link(id).url)!), habit: readB.id)
        _ = await a.sync.reconcileAll()
        try await a.sync.answer(id, request: "_b", yes: true)
        b.checkIn(readB)
        b.sync.feedMarks = { _ in FeedMarks(cur: 30, best: 30, marks: [.init(kind: "m", n: 30, day: b.today)]) }
        for _ in 0..<4 { _ = await a.sync.reconcileAll(); _ = await b.sync.reconcileAll() }

        func items(_ p: PPhone, mine: FeedMarks?) -> [FeedItem] {
            FeedBuilder.items(.init(streaks: p.data.sharedStreaks, results: p.data.results, myMarks: mine.map { [id: $0] } ?? [:],
                                    photos: [:], hidden: [], today: p.today, meName: "You", rules: SharedStreakRules()))
        }
        let onA = items(a, mine: nil), onB = items(b, mine: FeedMarks(cur: 30, best: 30, marks: [.init(kind: "m", n: 30, day: b.today)]))
        let bOnA = onA.filter { $0.userID == "_b" }, bOnB = onB.filter { $0.userID == "_b" }
        XCTAssertEqual(Set(bOnA.map(\.kind)), [.checkin, .milestone, .joined])
        XCTAssertEqual(Set(bOnA.filter { $0.kind != .joined }.map(\.id)), Set(bOnB.map(\.id)), "same keys on both phones")
        XCTAssertTrue(bOnB.allSatisfy { $0.isMe })

        let hidden = FeedBuilder.items(.init(streaks: a.data.sharedStreaks, results: a.data.results, myMarks: [:], photos: [:],
                                             hidden: ["_b"], today: a.today, meName: "You", rules: SharedStreakRules()))
        XCTAssertFalse(hidden.contains { $0.userID == "_b" }, "a hidden person makes no items")
        let later = FeedBuilder.items(.init(streaks: a.data.sharedStreaks, results: a.data.results, myMarks: [:], photos: [:],
                                            hidden: [], today: a.today.adding(31), meName: "You", rules: SharedStreakRules()))
        XCTAssertFalse(later.contains { $0.kind == .checkin }, "30-day window")
    }

    func testTogetherMilestonesUseOnlyFinalPeriods() {
        let start = today.adding(-12)
        var s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Walk", emoji: "🚶", schedule: .daily, startDay: start, firstWeekday: 2),
                             members: [], createdDay: start)
        s.pub = PublicShare(myUserID: "_a", ownerUserID: "_a", ownerSigningKey: Data(count: 32), joinTag: "t", joinState: .joined, myRecordName: "r")
        // 8 successful days ending 4 days ago: day 7 ended 5 days ago, final.
        s.ownerLedger = [SharedPeriodRun(first: today.adding(-11), last: today.adding(-4), count: 8, outcome: .succeeded)]
        let items = FeedBuilder.together(s, rules: SharedStreakRules(), today: today)
        XCTAssertEqual(items.map(\.n), [7])
        XCTAssertEqual(items.first?.day, today.adding(-5))
        // The same 7th day ending yesterday is not final yet.
        s.ownerLedger = [SharedPeriodRun(first: today.adding(-7), last: today.adding(-1), count: 7, outcome: .succeeded)]
        XCTAssertTrue(FeedBuilder.together(s, rules: SharedStreakRules(), today: today).isEmpty)
        // A second run that passes the first one's best: 8, a break, then 10.
        s.goal.startDay = today.adding(-40)
        s.createdDay = today.adding(-40)
        s.ownerLedger = [SharedPeriodRun(first: today.adding(-40), last: today.adding(-33), count: 8, outcome: .succeeded),
                         SharedPeriodRun(first: today.adding(-32), last: today.adding(-32), count: 1, outcome: .broken),
                         SharedPeriodRun(first: today.adding(-31), last: today.adding(-22), count: 10, outcome: .succeeded)]
        let t = FeedBuilder.together(s, rules: SharedStreakRules(), today: today)
        XCTAssertEqual(t.map(\.n), [7, 7, 9])
        XCTAssertEqual(t.map(\.best), [false, false, true])
        XCTAssertEqual(t.last?.day, today.adding(-23))
    }
}
