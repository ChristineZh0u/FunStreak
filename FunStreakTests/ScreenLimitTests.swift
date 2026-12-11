import FamilyControls
import XCTest
@testable import FunStreak

/// docs/SCREEN_LIMIT_PLAN.md: the day verdict and how it reaches the streak.
final class ScreenLimitTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    func at(_ m: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = la
        return c.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: mi))!
    }
    func day(_ d: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: d) }

    func v(_ d: LocalDay, now: Date, from: LocalDay? = LocalDay(year: 2026, month: 12, day: 1), started: Set<LocalDay> = [],
           over: [LocalDay: Date] = [:], paused: Set<LocalDay> = []) -> ScreenLimitVerdict {
        ScreenLimitVerdict.day(d, now: now, limitMinutes: 15, trackingFrom: from, started: started, overAt: over, paused: paused, in: la)
    }

    // MARK: the verdict table

    func testBeforeTheFirstTrackedDayNothingCounts() {
        XCTAssertEqual(v(day(10), now: at(12, 12, 9), from: day(11)), .notTracked)
        XCTAssertEqual(v(day(10), now: at(12, 12, 9), from: nil), .notTracked)
    }

    func testOverTheLimitFailsAtOnceEvenMidDay() {
        XCTAssertEqual(v(day(10), now: at(12, 10, 14), started: [day(10)], over: [day(10): at(12, 10, 13)]), .failed)
    }

    func testAPhantomEventEarlierThanPossibleIsDropped() {
        // Fired 10 minutes after 04:00 for a 15-minute limit: use cannot outrun the clock.
        XCTAssertEqual(v(day(10), now: at(12, 10, 14), started: [day(10)], over: [day(10): at(12, 10, 4, 10)]), .pending)
        XCTAssertEqual(v(day(10), now: at(12, 11, 5), started: [day(10)], over: [day(10): at(12, 10, 4, 10)]), .passed)
        XCTAssertEqual(v(day(10), now: at(12, 10, 14), started: [day(10)], over: [day(10): at(12, 10, 4, 15)]), .failed, "exactly possible")
    }

    func testTheDayIsPendingUntilFourAMThenPasses() {
        XCTAssertEqual(v(day(10), now: at(12, 11, 3, 59), started: [day(10)]), .pending)
        XCTAssertEqual(v(day(10), now: at(12, 11, 4, 0), started: [day(10)]), .passed)
    }

    func testNoMonitorOrNoAccessIsPausedNeverPassed() {
        XCTAssertEqual(v(day(10), now: at(12, 11, 5)), .paused, "the monitor never started that day")
        XCTAssertEqual(v(day(10), now: at(12, 11, 5), started: [day(10)], paused: [day(10)]), .paused, "no access that day")
    }

    func testTrackingStartsTodayOnlyWhenPastUseCounts() {
        XCTAssertEqual(ScreenLimitVerdict.trackingFrom(now: at(12, 10, 15), in: la, countsPastUse: true), day(10))
        XCTAssertEqual(ScreenLimitVerdict.trackingFrom(now: at(12, 10, 15), in: la, countsPastUse: false), day(11))
        XCTAssertEqual(ScreenLimitVerdict.trackingFrom(now: at(12, 11, 2), in: la, countsPastUse: true), day(10), "02:00 is the day before")
    }

    // MARK: with the model

    struct Granted: ScreenTimeMonitoring {
        var counts = true
        var isAuthorized: Bool { true }
        var countsPastUse: Bool { counts }
        func requestAuthorization() async throws {}
        func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {}
        func stopMonitoring(habitID: Habit.ID) {}
        func startLimitMonitoring(habitID: Habit.ID, limitMinutes: Int, selection: FamilyActivitySelection, countPastUse: Bool) throws -> Bool { counts }
    }

    final class Clock { var now: Date; init(_ d: Date) { now = d } }

    func model(_ clock: Clock, store: InMemoryScreenLimitStore, screenTime: ScreenTimeMonitoring = Granted()) -> AppModel {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = la
        return AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: cal), nightStore: InMemoryNightStore(),
                        screenTime: screenTime, limitStore: store, now: { clock.now })
    }

    /// A limit habit armed on the 10th at 10:00 (the selection is faked as non-empty through the store, see `arm`).
    func limitHabit(_ m: AppModel) -> Habit {
        let h = Habit(name: "Less phone", emoji: "📱", screenLimit: ScreenLimitSettings(limitMinutes: 15))
        m.upsertHabit(h)
        m.commit { $0.screenLimitFrom[h.id.uuidString] = LocalDay(year: 2026, month: 12, day: 10) }
        return h
    }

    func testPassedDaysBuildTheStreakAndAFailBreaksIt() {
        let clock = Clock(at(12, 10, 10)), store = InMemoryScreenLimitStore()
        let m = model(clock, store: store)
        let h = limitHabit(m)
        for d in 10...12 { store.markStarted(day(d), habit: h.id) }
        clock.now = at(12, 13, 9)
        m.refresh()
        XCTAssertEqual(m.current(habit: h.id), 3)
        XCTAssertFalse(m.missedPrompts().contains { $0.habitID == h.id }, "never 'did you forget?'")
        store.markStarted(day(13), habit: h.id)
        store.markOver(day(13), at: at(12, 13, 12), habit: h.id)
        m.refresh()
        XCTAssertEqual(m.current(habit: h.id), 0, "over today: the streak is lost at once")
        XCTAssertFalse(m.canUseSaveForDay(habit: h.id, day: day(13)), "a phone-judged fail cannot be saved")
    }

    func testAPausedDayNeitherCountsNorBreaks() {
        let clock = Clock(at(12, 10, 10)), store = InMemoryScreenLimitStore()
        let m = model(clock, store: store)
        let h = limitHabit(m)
        store.markStarted(day(10), habit: h.id)
        store.markStarted(day(12), habit: h.id)                        // the 11th: the monitor never ran
        clock.now = at(12, 13, 9)
        m.refresh()
        XCTAssertEqual(m.pausedLimitDays(h.id), [day(11)])
        XCTAssertEqual(m.current(habit: h.id), 2)
        XCTAssertFalse(m.canUseSaveForDay(habit: h.id, day: day(11)), "already skipped: no save spent")
    }

    func testRevokedAccessPausesTodayAndShowsIt() {
        struct Off: ScreenTimeMonitoring {
            var isAuthorized: Bool { false }
            func requestAuthorization() async throws {}
            func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {}
            func stopMonitoring(habitID: Habit.ID) {}
        }
        let clock = Clock(at(12, 11, 10)), store = InMemoryScreenLimitStore()
        let m = model(clock, store: store, screenTime: Off())
        let h = limitHabit(m)
        store.markStarted(day(11), habit: h.id)
        m.notePausedScreenLimits()
        XCTAssertEqual(m.limitToday(habit: h.id), .paused)
        clock.now = at(12, 12, 9)
        m.refresh()
        XCTAssertFalse(m.data.results.contains { $0.habitID == h.id && $0.day == day(11) }, "never a silent pass")
    }

    func testAPlannedBreakExcusesAFailedDay() {
        let clock = Clock(at(12, 10, 10)), store = InMemoryScreenLimitStore()
        let m = model(clock, store: store)
        let h = limitHabit(m)
        m.commit { $0.exceptions.append(StreakException(habitID: h.id, startDay: LocalDay(year: 2026, month: 12, day: 11),
                                                       endDay: LocalDay(year: 2026, month: 12, day: 11), reason: .sick, state: .approved,
                                                       requestedAt: clock.now, timeZoneID: la.identifier)) }
        for d in 10...12 { store.markStarted(day(d), habit: h.id) }
        store.markOver(day(11), at: at(12, 11, 20), habit: h.id)
        clock.now = at(12, 13, 9)
        m.refresh()
        XCTAssertFalse(m.data.results.contains { $0.habitID == h.id && $0.day == day(11) && $0.status == .failed })
        XCTAssertEqual(m.current(habit: h.id), 2, "the break keeps the run")
    }

    func testAReArmWithoutPastUseMarksTodayPaused() {
        let clock = Clock(at(12, 10, 10)), store = InMemoryScreenLimitStore()
        let m = model(clock, store: store, screenTime: Granted(counts: false))
        let h = limitHabit(m)
        var sel = FamilyActivitySelection(includeEntireCategory: true)
        _ = m.syncMonitoring(for: h, selection: sel)                     // empty selection: refused, nothing marked
        XCTAssertTrue(m.pausedLimitDays(h.id).isEmpty)
        sel = FamilyActivitySelection()
        XCTAssertNotNil(m.syncMonitoring(for: h, selection: sel), "no apps chosen: says so")
    }

    func testOldHabitsWithoutTheKeyDecode() throws {
        let json = Data(#"{"id":"00000000-0000-0000-0000-000000000001","name":"Run","emoji":"🏃"}"#.utf8)
        let h = try JSONDecoder().decode(Habit.self, from: json)
        XCTAssertNil(h.screenLimit)
        XCTAssertFalse(h.isPhoneJudged)
        let back = try JSONDecoder().decode(Habit.self, from: JSONEncoder().encode(Habit(name: "x", emoji: "x", screenLimit: .init(limitMinutes: 30))))
        XCTAssertEqual(back.screenLimit?.limitMinutes, 30)
    }
}
