import XCTest
@testable import FunStreak

/// The group flame and leaderboard with scheduled habits, migration, and a forged shared schedule.
final class ScheduleGroupTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Los_Angeles")!
    private var clock = Date()

    private func date(_ d: Int, _ h: Int = 12, _ month: Int = 3) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        return c.date(from: DateComponents(year: 2026, month: month, day: d, hour: h))!
    }
    private func local(_ d: Int, _ month: Int = 3) -> LocalDay { LocalDay(year: 2026, month: month, day: d) }

    private func makeModel() -> AppModel {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        return AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: c),
                        nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.clock })
    }

    func testMemberNotCountedWhenNothingDue() {
        clock = date(2)    // create the group Mon Mar 2, so a later day is after joinDay
        let model = makeModel()
        // A Mon/Wed/Fri habit. Saturday is not a due day.
        var run = model.addHabit(name: "Run", emoji: "🏃")
        run.schedule = .weekdays([2, 4, 6])
        model.updateHabit(run)
        let g = model.addGroup(name: "Fam", habitIDs: [run.id], demoMembers: [])
        // Check in on the due days so the member stays active (a heartbeat each of those days).
        for day in [11, 12, 13] { clock = date(day); model.toggleToday(habit: run.id) }
        clock = date(14)   // Sat 14
        model.refresh()    // adds today's heartbeat, as a real app open would
        let group = model.group(g.id)!
        let me = group.members.first(where: \.isMe)!
        let index = GroupStreakRules.index(model.effectiveResults)
        // Saturday: nothing due, so I am not counted that day.
        XCTAssertFalse(model.rules.isCounted(me, in: group, day: local(14), results: index))
        // Friday the 13th is due.
        XCTAssertTrue(model.rules.isCounted(me, in: group, day: local(13), results: index))
    }

    func testTimesPerWeekCountsUntilTargetThenNotCounted() {
        // Monday-first weeks so the window Mon 2 .. Sun 8 holds the taps. Group made the week before so days count.
        clock = date(24, 12, 2)   // late Feb: group created before the test week
        let model = makeModel()
        var h = model.addHabit(name: "Gym", emoji: "💪")
        h.schedule = .timesPerPeriod(.week, 2)
        model.updateHabit(h)
        let g = model.addGroup(name: "Fam", habitIDs: [h.id], demoMembers: [])
        // Monday-first: week of Mar 2 runs Mon 2 .. Sun 8. Done Mon 2 and Tue 3: target 2 met within the week.
        model.rules.firstWeekday = 2
        clock = date(2); model.toggleToday(habit: h.id)
        clock = date(3); model.toggleToday(habit: h.id)
        model.refresh()
        // Fetch the membership AFTER the check-ins so its heartbeat days are current.
        let group = model.group(g.id)!
        let me = group.members.first(where: \.isMe)!
        let index = GroupStreakRules.index(model.effectiveResults)
        XCTAssertTrue(model.rules.isCounted(me, in: group, day: local(3), results: index))   // 2nd tap day, still due
        XCTAssertFalse(model.rules.isCounted(me, in: group, day: local(4), results: index))  // target met -> not counted
    }

    func testMigrationMakesExistingHabitDaily() throws {
        // A v2 file whose habit has no "schedule" key: it loads as .daily.
        let json = #"{"version":2,"habits":[{"id":"11111111-1111-1111-1111-111111111111","name":"Run","emoji":"🏃"}],"groups":[],"results":[]}"#
        let data = try JSONDecoder().decode(AppData.self, from: Data(json.utf8))
        XCTAssertEqual(data.habits.first?.schedule, .daily)
    }

    func testForgedSharedScheduleIsClamped() {
        // A LinkPayload arriving from another zone with an out-of-range schedule is validated before use.
        let forged = Schedule.timesPerPeriod(.year, 9999)
        XCTAssertEqual(forged.validated(), .timesPerPeriod(.year, 365))
        let hugeWeekdays = Schedule.weekdays(Set(-100...100))
        XCTAssertEqual(hugeWeekdays.validated(), .weekdays([1, 2, 3, 4, 5, 6, 7]))
    }

    func testTimesPerMonthNotCountedAfterTargetMet() {
        clock = date(20, 12, 2)   // create the group in late Feb
        let model = makeModel()
        var h = model.addHabit(name: "Museum", emoji: "🏛️")
        h.schedule = .timesPerPeriod(.month, 2)
        model.updateHabit(h)
        let g = model.addGroup(name: "Fam", habitIDs: [h.id], demoMembers: [])
        // Two March taps meet the monthly target.
        clock = date(2); model.toggleToday(habit: h.id)
        clock = date(3); model.toggleToday(habit: h.id)
        model.refresh()
        let group = model.group(g.id)!
        let me = group.members.first(where: \.isMe)!
        let index = GroupStreakRules.index(model.effectiveResults)
        XCTAssertTrue(model.rules.isCounted(me, in: group, day: local(3), results: index))    // second tap day, still due
        XCTAssertFalse(model.rules.isCounted(me, in: group, day: local(10), results: index))  // target met -> not counted rest of month
    }

    func testScheduleChangeAppliesFromNextDayKeepsStreak() {
        clock = date(2)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        // Daily for Mon 2, Tue 3, Wed 4.
        clock = date(2); model.toggleToday(habit: h.id)
        clock = date(3); model.toggleToday(habit: h.id)
        clock = date(4); model.toggleToday(habit: h.id)
        XCTAssertEqual(model.current(habit: h.id), 3)
        // Change to Mon/Wed/Fri today. Past days keep counting; the streak is not rewritten to zero.
        var changed = model.habit(h.id)!
        changed.schedule = .weekdays([2, 4, 6])
        model.updateHabit(changed)
        XCTAssertGreaterThanOrEqual(model.current(habit: h.id), 1)
    }
}
