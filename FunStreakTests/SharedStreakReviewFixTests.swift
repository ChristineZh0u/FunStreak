import XCTest
@testable import FunStreak

/// M2d: the code-review fixes for shared streaks (M0-M2c), one test per point where it is testable.
@MainActor
final class SharedStreakReviewFixTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = la; return c }
    private func d(_ day: Int, _ month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }
    private func at(_ day: LocalDay, _ hour: Double) -> Date { day.start(in: la).addingTimeInterval(hour * 3600) }

    private func model() -> AppModel {
        AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: calendar), nightStore: InMemoryNightStore(),
                 screenTime: NoScreenTime(), now: { self.now }, backend: nil)
    }

    private func member(_ name: String, joined: LocalDay, creator: Bool = false, zone: String = "America/Los_Angeles",
                        heartbeats: Set<LocalDay>? = nil) -> SharedStreakMember {
        SharedStreakMember(memberID: UUID(), userID: name, name: name, habitID: UUID(), joinDay: joined, isCreator: creator,
                           timeZoneID: zone, heartbeatDays: heartbeats ?? Set((0..<60).map { d(1, 11).adding($0) }))
    }

    private func streak(_ schedule: Schedule, start: LocalDay, _ members: [SharedStreakMember]) -> SharedStreak {
        SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: schedule, startDay: start, firstWeekday: 2),
                     members: members, createdDay: start)
    }

    private func result(_ m: SharedStreakMember, _ day: LocalDay, _ status: ResultStatus = .done) -> DayResult {
        DayResult(memberID: m.memberID, habitID: m.habitID, day: day, status: status, updatedAt: Date(), timeZoneID: la.identifier)
    }

    // #1 The finished period is saved; a late undo after 36 h does not rewrite it.
    func testTheLedgerIsSavedAndALateUndoDoesNotRewriteHistory() throws {
        let m = model()
        let read = m.addHabit(name: "Read", emoji: "📖")
        let s = try XCTUnwrap(m.createSharedStreak(habit: read.id, startDay: m.todayKey))
        let day = m.todayKey
        let sam = SharedStreakMember(memberID: UUID(), userID: "sam", name: "Sam", habitID: UUID(), joinDay: day.adding(-5),
                                     timeZoneID: la.identifier, heartbeatDays: Set((0...9).map { day.adding(-5 + $0) }))
        m.commit { d in
            d.sharedStreaks[0].members.append(sam)
            d.results.append(DayResult(memberID: sam.memberID, habitID: sam.habitID, day: day, status: .done, updatedAt: self.now, timeZoneID: self.la.identifier))
        }
        m.toggleToday(habit: read.id)
        now = now.addingTimeInterval(3 * 86_400)                 // well past the 36 h mark
        m.refresh()
        XCTAssertEqual(m.sharedStreak(s.id)?.ledger.first?.outcome, .succeeded, "written by refresh, not computed each time")
        // Sam's phone sends an undo for that day much later: history stays.
        m.commit { d in
            let i = d.results.firstIndex { $0.memberID == sam.memberID }!
            d.results[i].status = .none
        }
        XCTAssertEqual(m.sharedStatus(m.sharedStreak(s.id)!).best, 1)
        XCTAssertEqual(m.sharedStreak(s.id)?.ledger.first?.count, 1)
    }

    // #2 An existing habit can become a shared streak; the editor shows the resolved start.
    func testAnExistingHabitCanBeShared() {
        let m = model()
        let read = m.addHabit(name: "Read", emoji: "📖")
        let draft = HabitEditorState(habit: read)
        draft.sharedOn = true
        XCTAssertTrue(draft.save(into: m))
        XCTAssertEqual(m.sharedStreak(linkedTo: read.id)?.members.first?.habitID, read.id)
        let weekly = SharedStreakGoal(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3), startDay: d(2), firstWeekday: 2)
        XCTAssertEqual(SharedStreakPeriods.resolvedStart(weekly), d(7), "a mid-week start resolves to the next week")
    }

    // #4 Old or partial files keep the streak; an unknown rule survives and shows as unsupported.
    func testDecodingIsLenientAndKeepsAnUnknownRule() throws {
        let json = """
        {"id":"\(UUID().uuidString)","createdDay":"2026-12-01",
         "goal":{"name":"Read Together","emoji":"📖","schedule":{"type":"daily"},"rule":"groupTotal","startDay":"2026-12-01","firstWeekday":44},
         "members":[{"memberID":"\(UUID().uuidString)","habitID":"\(UUID().uuidString)","joinDay":"2026-12-01"},{"broken":true}]}
        """
        let s = try JSONDecoder().decode(SharedStreak.self, from: Data(json.utf8))
        XCTAssertEqual(s.members.count, 1, "a bad member is dropped, the streak kept")
        XCTAssertTrue(s.ledger.isEmpty)
        XCTAssertNil(s.cloud)
        XCTAssertEqual(s.goal.firstWeekday, 7)
        XCTAssertFalse(s.goal.isRuleKnown)
        let again = try JSONDecoder().decode(SharedStreak.self, from: JSONEncoder().encode(s))
        XCTAssertFalse(again.goal.isRuleKnown, "the unknown rule is written back unchanged")
        XCTAssertEqual(SharedStreakRules().status(s, results: [:], now: at(d(3), 12), today: d(3)).state, .unsupported)
    }

    // #5 A weekday set with no real weekday cannot hang.
    func testABadWeekdaySetDoesNotHang() {
        let g = SharedStreakGoal(name: "x", emoji: "🔥", schedule: .weekdays([0, 9]), startDay: d(1), firstWeekday: 2)
        XCTAssertEqual(SharedStreakPeriods.firstPeriod(startingOnOrAfter: d(1), goal: g).start, d(1))
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(2), goal: g)?.start, d(2))
    }

    // #8 A second break in a row keeps the note about the run that was lost.
    func testTwoBreaksInARowKeepTheLostRun() {
        let runs = [SharedPeriodRun(first: d(1), last: d(4), count: 4, outcome: .succeeded),
                    SharedPeriodRun(first: d(5), last: d(6), count: 2, outcome: .broken)]
        XCTAssertEqual(SharedStreakRules.fold(runs).lostByLastBreak, 4)
    }

    // #9 Deleting my linked habit makes me not take part, with a hint, and I can relink.
    func testADeletedLinkedHabitMakesMeInactiveUntilRelinked() throws {
        let m = model()
        let read = m.addHabit(name: "Read", emoji: "📖")
        let s = try XCTUnwrap(m.createSharedStreak(habit: read.id, startDay: m.todayKey))
        m.deleteHabit(read.id)
        let st = m.sharedStatus(m.sharedStreak(s.id)!)
        XCTAssertEqual(st.currentPeriod?.progress.first { $0.memberID == AppData.meID }?.state, .inactive)
        XCTAssertTrue(m.isMyHabitMissing(m.sharedStreak(s.id)!))
        let other = m.addHabit(name: "Reading", emoji: "📚")
        m.relinkSharedStreak(s.id, habit: other.id)
        XCTAssertFalse(m.isMyHabitMissing(m.sharedStreak(s.id)!))
    }

    // #10 "Done together" only when the period can actually succeed.
    func testMetTogetherNeedsAPeriodThatCanSucceed() {
        let s = streak(.daily, start: d(1), [])
        let p = SharedStreakPeriod(start: d(1), end: d(1))
        let row = SharedStreakProgress(memberID: AppData.meID, userID: nil, name: "Alex", done: 1, target: 1, state: .active, met: true, settled: false)
        let waiting = PeriodEvaluation(period: p, outcome: .waiting, isFinal: false, allMet: true, progress: [row])
        XCTAssertFalse(TodayViewModel.sharedCard(s, SharedStreakStatus(state: .waiting(needed: 1), current: 0, best: 0, currentPeriod: waiting, waitingOn: [])).metTogether)
        var open = waiting; open.outcome = .open
        XCTAssertTrue(TodayViewModel.sharedCard(s, SharedStreakStatus(state: .active, current: 1, best: 1, currentPeriod: open, waitingOn: [])).metTogether)
    }

    // #11 A provisional +1 only while every earlier unfinished period is met.
    func testProvisionalNeedsEarlierOpenPeriodsMet() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        let s = streak(.daily, start: d(1), [a, b])
        // Day 1: only Alex (still open within 36 h). Day 2: both done.
        let results = [result(a, d(1)), result(a, d(2)), result(b, d(2))]
        let st = SharedStreakRules().status(s, results: ResultIndex.index(results), now: at(d(2), 20), today: d(2))
        XCTAssertEqual(st.current, 0, "day 1 can still break the run")
    }

    // #12 Before the first period the people are still listed.
    func testPeopleShowBeforeTheFirstPeriod() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(1))
        let s = streak(.timesPerPeriod(.week, 3), start: d(7), [a, b])
        let st = SharedStreakRules().status(s, results: [:], now: at(d(2), 12), today: d(2))
        XCTAssertEqual(st.currentPeriod?.progress.count, 2)
    }

    // #13 Delete is a domain rule.
    func testCanDeleteOnlyWhenAlone() {
        let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Me", habitID: UUID(), joinDay: d(1), isCreator: true, timeZoneID: "UTC")
        var other = member("Sam", joined: d(1))
        XCTAssertTrue(SharedStreakRules.canDelete(streak(.daily, start: d(1), [me]), me: AppData.meID))
        XCTAssertFalse(SharedStreakRules.canDelete(streak(.daily, start: d(1), [me, other]), me: AppData.meID))
        other.leftDay = d(3)
        XCTAssertTrue(SharedStreakRules.canDelete(streak(.daily, start: d(1), [me, other]), me: AppData.meID))
    }

    // #14 Target changes: sorted, and from the next period start.
    func testTargetChangesAreSortedAndStartNextPeriod() {
        var g = SharedStreakGoal(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3), startDay: d(30, 11), firstWeekday: 2,
                                 targetChanges: [.init(from: d(21), target: 5), .init(from: d(14), target: 4)])
        XCTAssertEqual(g.target(at: d(14)), 4)
        XCTAssertEqual(g.target(at: d(28)), 5)
        g.targetChanges = []
        g.changeTarget(to: 2, today: d(2))                     // Wednesday
        XCTAssertEqual(g.targetChanges, [.init(from: d(7), target: 2)], "from next Monday, never this week")
        XCTAssertEqual(g.target(at: d(30, 11)), 3)
    }

    // #15 The app's zone is the fallback; a check-in counts as a sign of life.
    func testFallbackZoneAndCheckInsCountAgainstQuiet() {
        var rules = SharedStreakRules()
        rules.fallbackZone = la
        let a = member("Alex", joined: d(1, 11), creator: true)
        let b = member("Sam", joined: d(1, 11), zone: "Not/AZone", heartbeats: [])     // no heartbeat records at all
        let c = member("Kai", joined: d(1, 11))
        let s = streak(.daily, start: d(1, 11), [a, b, c])
        let results = [result(b, d(29, 11)), result(b, d(30, 11))]
        let e = rules.evaluate(s, period: SharedStreakPeriod(start: d(1), end: d(1)), results: ResultIndex.index(results), now: at(d(1), 12))
        XCTAssertEqual(e.progress.map(\.state), [.active, .active, .active], "Sam checked in, so Sam is not quiet")
        // Sam's day 1 deadline uses the app's zone: final 36 h after LA midnight.
        XCTAssertFalse(rules.evaluate(s, period: SharedStreakPeriod(start: d(1), end: d(1)), results: [:], now: at(d(3), 11)).isFinal)
        XCTAssertTrue(rules.evaluate(s, period: SharedStreakPeriod(start: d(1), end: d(1)), results: [:], now: at(d(3), 13)).isFinal)
    }
}
