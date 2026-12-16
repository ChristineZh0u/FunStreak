import XCTest
@testable import FunStreak

/// docs/DAY_START_PLAN.md: the app's day runs 04:00 to 04:00 local time.
final class DayClockTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0, _ tz: TimeZone? = nil) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz ?? la
        return c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }
    func day(_ y: Int, _ m: Int, _ d: Int) -> LocalDay { LocalDay(year: y, month: m, day: d) }

    func testTheBoundaryTable() {
        let rows: [(Date, LocalDay)] = [
            (at(2026, 12, 10, 23, 59), day(2026, 12, 10)),
            (at(2026, 12, 11, 0, 0), day(2026, 12, 10)),
            (at(2026, 12, 11, 3, 59), day(2026, 12, 10)),
            (at(2026, 12, 11, 4, 0), day(2026, 12, 11)),
            (at(2027, 3, 14, 3, 30), day(2027, 3, 13)),          // after the spring-forward jump 02:00 -> 03:00
            (at(2027, 3, 14, 4, 0), day(2027, 3, 14)),
        ]
        for (date, expected) in rows { XCTAssertEqual(DayClock.day(for: date, in: la), expected, "\(date)") }
        XCTAssertEqual(DayClock.day(for: at(2026, 12, 11, 1, 30), in: la, startHour: 0), day(2026, 12, 11), "midnight rule")
    }

    func testFallBackBothOneThirtiesAreTheDayBefore() {
        let first = at(2026, 11, 1, 1, 30)
        let second = first.addingTimeInterval(3600)                     // the repeated 01:30
        XCTAssertEqual(DayClock.day(for: first, in: la), day(2026, 10, 31))
        XCTAssertEqual(DayClock.day(for: second, in: la), day(2026, 10, 31))
        XCTAssertEqual(DayClock.end(of: day(2026, 10, 31), in: la).timeIntervalSince(DayClock.start(of: day(2026, 10, 31), in: la)), 25 * 3600)
    }

    func testStartAndEndAreFourAMAndASpringDayIs23Hours() {
        XCTAssertEqual(DayClock.start(of: day(2026, 12, 10), in: la), at(2026, 12, 10, 4))
        XCTAssertEqual(DayClock.end(of: day(2026, 12, 10), in: la), at(2026, 12, 11, 4))
        XCTAssertEqual(DayClock.end(of: day(2027, 3, 13), in: la).timeIntervalSince(DayClock.start(of: day(2027, 3, 13), in: la)), 23 * 3600)
        XCTAssertEqual(DayClock.start(of: day(2026, 12, 10), in: la, startHour: 0), day(2026, 12, 10).start(in: la))
    }

    func testTheSameInstantIsItsOwnDayInEachZone() {
        let instant = at(2026, 12, 11, 2, 0, tokyo)                       // 02:00 Tokyo = 09:00 the day before in LA
        XCTAssertEqual(DayClock.day(for: instant, in: tokyo), day(2026, 12, 10))
        XCTAssertEqual(DayClock.day(for: instant, in: la), day(2026, 12, 10))
        let later = at(2026, 12, 11, 5, 0, tokyo)
        XCTAssertEqual(DayClock.day(for: later, in: tokyo), day(2026, 12, 11))
        XCTAssertEqual(DayClock.day(for: later, in: la), day(2026, 12, 10))
    }

    // MARK: the switch at the update

    func testAnUpdateAt0130KeepsTheCivilDateUntilFour() {
        let launch = at(2026, 12, 11, 1, 30)
        let switchAt = DayClock.switchMoment(firstLaunch: launch, in: la)
        XCTAssertEqual(switchAt, at(2026, 12, 11, 4))
        func today(_ d: Date) -> LocalDay { DayClock.day(for: d, in: la, startHour: DayClock.effectiveHour(d, from: switchAt)) }
        XCTAssertEqual(today(launch), day(2026, 12, 11), "a tap at 01:00 under the old build was the 11th: still the 11th")
        XCTAssertEqual(today(at(2026, 12, 11, 3, 59)), day(2026, 12, 11))
        XCTAssertEqual(today(at(2026, 12, 11, 4, 0)), day(2026, 12, 11), "never back to the 10th")
        XCTAssertEqual(today(at(2026, 12, 11, 23, 59)), day(2026, 12, 11))
        XCTAssertEqual(today(at(2026, 12, 12, 0, 30)), day(2026, 12, 11), "the new rule from the next night on")
        XCTAssertEqual(today(at(2026, 12, 12, 4, 0)), day(2026, 12, 12))
    }

    func testAnUpdateInTheDaySwitchesAtOnce() {
        let launch = at(2026, 12, 11, 10, 0)
        let switchAt = DayClock.switchMoment(firstLaunch: launch, in: la)
        XCTAssertEqual(switchAt, launch)
        XCTAssertEqual(DayClock.effectiveHour(at(2026, 12, 12, 0, 30), from: switchAt), 4)
        XCTAssertEqual(DayClock.effectiveHour(launch, from: nil), 0, "not stamped: midnight")
    }

    func testTheModelStampsOnceAndNeverRebucketsOldCheckIns() {
        var clock = at(2026, 12, 11, 1, 30)
        let repo = InMemoryRepository()
        // The old build checked in at 01:00 on the 11th: stored as the 11th.
        let h = Habit(name: "Read", emoji: "📖")
        try? repo.save(AppData(habits: [h], groups: [], results: [DayResult(memberID: AppData.meID, habitID: h.id, day: day(2026, 12, 11),
                                                                            status: .done, updatedAt: clock, timeZoneID: la.identifier)]))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = la
        let model = AppModel(repository: repo, calculator: StreakCalculator(calendar: cal), nightStore: InMemoryNightStore(),
                             screenTime: NoScreenTime(), now: { clock })
        XCTAssertEqual(model.data.dayStartFrom, at(2026, 12, 11, 4))
        XCTAssertEqual(model.todayKey, day(2026, 12, 11))
        XCTAssertTrue(model.isCompletedToday(habit: h.id), "the 01:00 tap still counts for today")
        clock = at(2026, 12, 12, 2, 0)                                    // the next night, 02:00: still the 11th, done
        XCTAssertEqual(model.todayKey, day(2026, 12, 11))
        XCTAssertTrue(model.isCompletedToday(habit: h.id))
        XCTAssertEqual(model.current(habit: h.id), 1, "no double count, no break")
        clock = at(2026, 12, 12, 9, 0)
        XCTAssertEqual(model.current(habit: h.id), 1, "yesterday done, today open: the streak stays")
        XCTAssertEqual(model.data.dayStartFrom, at(2026, 12, 11, 4), "stamped once")
    }

    func testAtRiskAfterMidnightUntilFour() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = la
        XCTAssertTrue(AtRiskPolicy.isAtRisk(due: true, completedToday: false, currentStreak: 3, now: at(2026, 12, 11, 2), calendar: cal, dayStartHour: 4))
        XCTAssertFalse(AtRiskPolicy.isAtRisk(due: true, completedToday: false, currentStreak: 3, now: at(2026, 12, 11, 2), calendar: cal, dayStartHour: 0),
                       "before the switch the night belongs to a fresh day")
        XCTAssertFalse(AtRiskPolicy.isAtRisk(due: true, completedToday: false, currentStreak: 3, now: at(2026, 12, 11, 4), calendar: cal, dayStartHour: 4))
        XCTAssertTrue(AtRiskPolicy.isAtRisk(due: true, completedToday: false, currentStreak: 3, now: at(2026, 12, 11, 19), calendar: cal, dayStartHour: 4))
    }

    /// Shared finality keeps the midnight end plus 36 h: a tap for the 10th made at 01:30 on the 11th is far inside it.
    func testALateNightTapIsInsideTheSharedGrace() {
        let tap = at(2026, 12, 11, 1, 30)
        XCTAssertLessThan(tap, day(2026, 12, 10).end(in: la).addingTimeInterval(ResultIndex.finalGrace))
        XCTAssertEqual(DayClock.day(for: tap, in: la), day(2026, 12, 10))
    }

    func testADatePickerTodayMeansTheAppsToday() {
        let now = at(2026, 12, 11, 1, 30)
        XCTAssertEqual(DayClock.picked(at(2026, 12, 11, 0, 1), now: now, in: la, startHour: 4), day(2026, 12, 10))
        XCTAssertEqual(DayClock.picked(at(2026, 12, 14, 12), now: now, in: la, startHour: 4), day(2026, 12, 14))
    }

    func testASleepNightKeyIsNotMovedByTheFourAMRule() {
        XCTAssertEqual(NightKey.night(for: at(2026, 12, 11, 3, 59), in: la), NightKey.night(for: at(2026, 12, 11, 4, 0), in: la))
    }

    func testOldDataWithoutTheKeyDecodesAsNotStamped() throws {
        let old = try JSONEncoder().encode(AppData())
        var json = try JSONSerialization.jsonObject(with: old) as! [String: Any]
        json.removeValue(forKey: "dayStartFrom")
        let back = try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.dayStartFrom)
    }
}
