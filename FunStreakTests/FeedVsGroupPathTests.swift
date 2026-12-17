import XCTest
@testable import FunStreak

/// "My friend's check-in is in my Feed, but the group page does not show it." Each path: friend B checks in, one sync on B,
/// one sync on A; then A's Feed (check-in item), A's group page row for B (met, done) and B's number after the name.
@MainActor
final class FeedVsGroupPathTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)       // 2027-01-15 08:00 UTC = 00:00 in Los Angeles
    private var db: InMemoryPublicDB!
    private var savedName: String?

    override func setUp() {
        db = InMemoryPublicDB(now: { self.now })
        savedName = UserDefaults.standard.string(forKey: "displayName")
        UserDefaults.standard.set("Sam", forKey: "displayName")
    }
    override func tearDown() { UserDefaults.standard.set(savedName, forKey: "displayName") }

    private func model(_ user: UserID, habits: [Habit], tz: String = "America/Los_Angeles") -> AppModel {
        let repo = InMemoryRepository()
        try? repo.save(AppData(habits: habits, groups: [], results: []))
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!
        return AppModel(repository: repo, calculator: StreakCalculator(calendar: c), nightStore: InMemoryNightStore(),
                        screenTime: NoScreenTime(), now: { self.now }, backend: nil,
                        publicStore: db.store(for: user), keyStore: InMemoryKeyStore())
    }

    struct Seen { var feed: Bool; var met: Bool; var done: Int; var state: MemberPeriodState?; var number: Int?; var note: String?; var nudge: Bool }

    /// A owner, B member. `joinedDaysAgo`: B joined that many days before the check-in day.
    private func run(schedule: Schedule = .daily, sleep: SleepSettings? = nil, joinedDaysAgo: Int = 3, bZone: String = "America/Los_Angeles",
                     hour: Double = 12) async throws -> Seen {
        now = Date(timeIntervalSince1970: 1_800_000_000).addingTimeInterval(12 * 3600)   // noon in LA on the start day
        let hA = Habit(name: "Read", emoji: "📖", sleep: sleep, schedule: schedule)
        let hB = Habit(name: "Read", emoji: "📖", sleep: sleep, schedule: schedule)
        let a = model("_a", habits: [hA]), b = model("_b", habits: [hB], tz: bZone)
        let s = try XCTUnwrap(a.createSharedStreak(habit: hA.id, startDay: a.todayKey))
        guard case .link(let link) = await a.startInvite(sharedStreak: s.id) else { throw XCTSkip("no link") }
        await b.openJoinLink(link)
        await b.finishPublicJoin(linking: hB.id)
        await a.syncGroups(force: true)
        await a.answerJoinRequest(s.id, user: "_b", yes: true)
        for _ in 0..<2 { await b.syncGroups(force: true); await a.syncGroups(force: true) }
        // Days pass (both phones open the app each day, as people do).
        for _ in 0..<joinedDaysAgo {
            now = now.addingTimeInterval(86_400)
            await b.syncGroups(force: true); await a.syncGroups(force: true)
        }
        now = Calendar.current.startOfDay(for: now).addingTimeInterval(0)        // keep the date, set the hour in LA below
        var la = Calendar(identifier: .gregorian); la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        now = la.date(bySettingHour: Int(hour), minute: Int((hour - Double(Int(hour))) * 60), second: 0, of: now)!
        b.toggleToday(habit: hB.id, confirmed: true)
        await b.syncGroups(force: true)
        await a.syncGroups(force: true)
        let st = try XCTUnwrap(a.sharedStreak(s.id))
        let bm = try XCTUnwrap(st.members.first { $0.userID == "_b" })
        let row = a.sharedStatus(st).currentPeriod?.progress.first { $0.memberID == bm.memberID }
        let feed = a.feedItems.contains { $0.kind == .checkin && $0.userID == "_b" && min($0.day, a.todayKey) == a.todayKey }
        let line = TodayViewModel.sharedCard(st, model: a).lines.first { $0.id == bm.memberID }
        let seen = Seen(feed: feed, met: row?.met ?? false, done: row?.done ?? 0, state: row?.state, number: a.memberStreaks(st)[bm.memberID],
                        note: memberPendingText(line?.pending), nudge: a.canNudge(st, member: bm))
        print("PATH schedule=\(schedule) sleep=\(sleep != nil) joinedDaysAgo=\(joinedDaysAgo) bZone=\(bZone) hour=\(hour): feed=\(seen.feed) met=\(seen.met) done=\(seen.done) state=\(String(describing: seen.state)) number=\(String(describing: seen.number))")
        return seen
    }

    func testDailyFriendShowsOnBoth() async throws {
        let s = try await run()
        XCTAssertTrue(s.feed); XCTAssertTrue(s.met, "the group page row counts it"); XCTAssertEqual(s.number, 1)
    }

    func testFriendWhoJoinedTodayIsInTheFeedButCountsFromTomorrow() async throws {
        let s = try await run(joinedDaysAgo: 0)
        XCTAssertTrue(s.feed)
        XCTAssertEqual(s.state, .joining)
        XCTAssertEqual(s.note, tr("checked in"), "the row says B checked in (it counts from tomorrow)")
    }

    func testWeeklyFriend() async throws {
        let s = try await run(schedule: .timesPerPeriod(.week, 3))
        XCTAssertTrue(s.feed); XCTAssertEqual(s.done, 1, "1 of 3 on the row")
    }

    func testSleepFriend() async throws {
        let s = try await run(sleep: SleepSettings(bedtimeMinutes: 23 * 60, wakeMinutes: 7 * 60, thresholdMinutes: 10), hour: 23.5)
        XCTAssertTrue(s.feed)
        print("PATH sleep met:", s.met)
    }

    func testFriendAheadInTokyo() async throws {
        let s = try await run(bZone: "Asia/Tokyo", hour: 18)               // 18:00 in LA = 11:00 next day in Tokyo
        XCTAssertTrue(s.feed)
        XCTAssertFalse(s.met, "it is the group's next day")
        XCTAssertEqual(s.note, tr("checked in for tomorrow (their time)"), "the row says so instead of 'not yet'")
    }

    /// Kiritimati (UTC+14) at 3 AM in LA, before my 4 AM day turns: their day can be 2 ahead of mine. The simulator showed
    /// "Sam, Nudge" here before the fix.
    func testFriendTwoDaysAheadInKiritimatiIsNotNudged() async throws {
        let s = try await run(bZone: "Pacific/Kiritimati", hour: 3)
        XCTAssertTrue(s.feed)
        XCTAssertFalse(s.met)
        XCTAssertEqual(s.note, tr("checked in for tomorrow (their time)"))
        XCTAssertFalse(s.nudge, "no Nudge for someone who already checked in")
    }

    /// A friend's result 2 days ahead of my day is kept (it was dropped while the Feed showed it); 3 is not plausible.
    func testAResultTwoDaysAheadIsKept() {
        let today = LocalDay(year: 2026, month: 12, day: 16)
        XCTAssertTrue(Limits.plausibleDay(today.adding(2), joinDay: today, today: today))
        XCTAssertFalse(Limits.plausibleDay(today.adding(3), joinDay: today, today: today))
    }

    /// A US + China group: 07:00 in LA is 23:00 the same date in Shanghai, so it counts today; 18:00 in LA is 10:00 the
    /// next day in Shanghai, so the row says "checked in for tomorrow".
    func testAChinaFriendInTheirEveningCountsToday() async throws {
        let evening = try await run(bZone: "Asia/Shanghai", hour: 7)
        XCTAssertTrue(evening.feed); XCTAssertTrue(evening.met, "their evening is the same date as my morning")
    }

    func testAChinaFriendInTheirMorningIsADayAhead() async throws {
        let morning = try await run(bZone: "Asia/Shanghai", hour: 18)
        XCTAssertTrue(morning.feed); XCTAssertFalse(morning.met)
        XCTAssertEqual(morning.note, tr("checked in for tomorrow (their time)"))
    }
}
