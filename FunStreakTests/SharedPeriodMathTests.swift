import XCTest
@testable import FunStreak

/// Shared streaks M1a: periods per schedule, who is active from when, and which habits can be linked.
/// Placeholder names only (the repo is public). December 2026: Tue 1 ... Sun 6, Mon 7.
final class SharedPeriodMathTests: XCTestCase {
    private func d(_ day: Int, _ month: Int = 12, _ year: Int = 2026) -> LocalDay { LocalDay(year: year, month: month, day: day) }
    private func goal(_ s: Schedule, start: LocalDay? = nil, firstWeekday: Int = 2) -> SharedStreakGoal {
        SharedStreakGoal(name: "Gym Together", emoji: "🏋️", schedule: s, startDay: start ?? d(1), firstWeekday: firstWeekday)
    }
    private func member(joined: LocalDay, creator: Bool = false) -> SharedStreakMember {
        SharedStreakMember(memberID: UUID(), userID: nil, name: "Alex", habitID: UUID(), joinDay: joined, isCreator: creator,
                           timeZoneID: "America/Los_Angeles")
    }

    // MARK: Periods per schedule

    func testDailyIsOneDay() {
        let g = goal(.daily)
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(3), goal: g), SharedStreakPeriod(start: d(3), end: d(3)))
        XCTAssertEqual(SharedStreakPeriods.periods(goal: g, from: d(1), through: d(3)).map(\.start), [d(1), d(2), d(3)])
    }

    func testWeekdaysHaveNoPeriodOnOffDays() {
        let g = goal(.weekdays([2, 4, 6]))                      // Mon, Wed, Fri
        XCTAssertNil(SharedStreakPeriods.period(containing: d(1), goal: g), "Tuesday asks nothing")
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(2), goal: g)?.start, d(2))
        XCTAssertEqual(SharedStreakPeriods.periods(goal: g, from: d(1), through: d(7)).map(\.start), [d(2), d(4), d(7)])
    }

    func testEveryNDaysFollowsItsAnchor() {
        let g = goal(.everyNDays(n: 3, start: d(1)))
        XCTAssertEqual(SharedStreakPeriods.periods(goal: g, from: d(1), through: d(10)).map(\.start), [d(1), d(4), d(7), d(10)])
        XCTAssertEqual(SharedStreakPeriods.firstPeriod(startingOnOrAfter: d(5), goal: g).start, d(7))
        XCTAssertNil(SharedStreakPeriods.period(containing: d(2), goal: g))
    }

    func testWeekUsesTheOwnersFirstWeekday() {
        let monday = goal(.timesPerPeriod(.week, 3), firstWeekday: 2)
        let sunday = goal(.timesPerPeriod(.week, 3), firstWeekday: 1)
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(2), goal: monday), SharedStreakPeriod(start: d(30, 11), end: d(6)))
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(2), goal: sunday), SharedStreakPeriod(start: d(29, 11), end: d(5)))
        // Sunday the 6th: the last day of a Monday week, the first day of a Sunday week.
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(6), goal: monday)?.start, d(30, 11))
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(6), goal: sunday)?.start, d(6))
    }

    func testMonthAndYearIncludingLeapFebruary() {
        let m = goal(.timesPerPeriod(.month, 4))
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(15, 2, 2028), goal: m), SharedStreakPeriod(start: d(1, 2, 2028), end: d(29, 2, 2028)))
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(15, 2, 2027), goal: m)?.end, d(28, 2, 2027))
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(31, 12), goal: m)?.end, d(31, 12))
        XCTAssertEqual(SharedStreakPeriods.next(after: SharedStreakPeriod(start: d(1, 12), end: d(31, 12)), goal: m).start, d(1, 1, 2027))
        let y = goal(.timesPerPeriod(.year, 50))
        XCTAssertEqual(SharedStreakPeriods.period(containing: d(2), goal: y), SharedStreakPeriod(start: d(1, 1), end: d(31, 12)))
    }

    func testAWeekAcrossTheDSTChangeIsStillSevenDays() {
        // US DST ends Sun 1 Nov 2026. Dates have no times, so the week is unaffected.
        let g = goal(.timesPerPeriod(.week, 3), firstWeekday: 1)
        let p = SharedStreakPeriods.period(containing: d(3, 11), goal: g)!
        XCTAssertEqual(p.start, d(1, 11))
        XCTAssertEqual(p.start.days(to: p.end), 6)
    }

    // MARK: Who is active from when

    func testTheCreatorStartsOnTheStartDay() {
        // The creator already has a long personal streak; the shared streak still starts at its own start day.
        let g = goal(.daily, start: d(3))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(1), creator: true), goal: g), d(3))
        // A weekly goal starting mid-week begins with the next full week.
        let w = goal(.timesPerPeriod(.week, 3), start: d(2))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(2), creator: true), goal: w), d(7))
        // Starting on the week's first day counts that week.
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(30, 11), creator: true), goal: goal(.timesPerPeriod(.week, 3), start: d(30, 11))), d(30, 11))
    }

    func testAJoinerCountsFromTheSameDayAndInThePeriodThatContainsIt() {
        let daily = goal(.daily)
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(2)), goal: daily), d(2), "daily: the same day")
        // The goal started on a Monday, so the joiner counts in the current week too.
        let weekly = goal(.timesPerPeriod(.week, 3), start: d(30, 11))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(2)), goal: weekly), d(30, 11), "mid-week: this week")
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(7)), goal: weekly), d(7), "on day one: that week")
        let monthly = goal(.timesPerPeriod(.month, 5), start: d(1))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(9)), goal: monthly), d(1), "this month")
        let wd = goal(.weekdays([2, 4, 6]))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(2)), goal: wd), d(2), "a due day: the same day")
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(3)), goal: wd), d(4), "not due: the next due day")
    }

    func testAJoinerNeverCountsBeforeTheCreatorsFirstPeriod() {
        // The goal starts mid-week, so its first week is the next one for everybody.
        let w = goal(.timesPerPeriod(.week, 3), start: d(2))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(3)), goal: w), d(7))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(1)), goal: w), d(7))
    }

    func testAJoinerBeforeTheStartWaitsForTheStart() {
        let g = goal(.daily, start: d(10))
        XCTAssertEqual(SharedStreakPeriods.activeFrom(member(joined: d(2)), goal: g), d(10))
    }

    // MARK: Linking a habit

    func testCompatibleHabits() {
        let weekly = goal(.timesPerPeriod(.week, 3))
        XCTAssertTrue(SharedStreakPeriods.isCompatible(Habit(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3)), weekly))
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 2)), weekly))
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.month, 3)), weekly))
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Read", emoji: "📖"), weekly))
        XCTAssertTrue(SharedStreakPeriods.isCompatible(Habit(name: "Read", emoji: "📖"), goal(.daily)))
        XCTAssertTrue(SharedStreakPeriods.isCompatible(Habit(name: "Run", emoji: "🏃", schedule: .weekdays([2, 4])), goal(.weekdays([4, 2]))))
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Run", emoji: "🏃", schedule: .weekdays([2])), goal(.weekdays([2, 4]))))
        XCTAssertTrue(SharedStreakPeriods.isCompatible(Habit(name: "Sleep", emoji: "😴", sleep: SleepSettings()), goal(.daily)), "sleep habits link")
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Sleep", emoji: "😴", sleep: SleepSettings(), schedule: .weekdays([2])), goal(.daily)),
                       "the schedule must still match")
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Phone", emoji: "📱", screenLimit: ScreenLimitSettings()), goal(.daily)),
                       "a Screen Time limit habit never links")
    }

    func testEveryNDaysNeedsTheSameNAndPhase() {
        let g = goal(.everyNDays(n: 3, start: d(1)))
        XCTAssertTrue(SharedStreakPeriods.isCompatible(Habit(name: "Swim", emoji: "🏊", schedule: .everyNDays(n: 3, start: d(7))), g), "same phase")
        XCTAssertTrue(SharedStreakPeriods.isCompatible(Habit(name: "Swim", emoji: "🏊", schedule: .everyNDays(n: 3, start: d(22, 11))), g), "earlier, same phase")
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Swim", emoji: "🏊", schedule: .everyNDays(n: 3, start: d(2))), g), "other phase")
        XCTAssertFalse(SharedStreakPeriods.isCompatible(Habit(name: "Swim", emoji: "🏊", schedule: .everyNDays(n: 4, start: d(1))), g))
    }

    func testJoiningLinksTheOneMatchingHabitByDefault() {
        let g = goal(.daily)
        let read = Habit(name: "Read", emoji: "📖")
        let gym = Habit(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3))
        XCTAssertEqual(SharedStreakPeriods.defaultLink(habits: [gym, read], goal: g)?.id, read.id)
        XCTAssertNil(SharedStreakPeriods.defaultLink(habits: [read, Habit(name: "Walk", emoji: "🚶")], goal: g), "two matches: the person picks")
        XCTAssertNil(SharedStreakPeriods.defaultLink(habits: [gym], goal: g), "none: offer a new habit")
    }

    func testTargetChangesApplyFromTheirPeriod() {
        var g = goal(.timesPerPeriod(.week, 3))
        g.targetChanges = [.init(from: d(14), target: 4)]
        XCTAssertEqual(g.target(at: d(7)), 3)
        XCTAssertEqual(g.target(at: d(14)), 4)
        XCTAssertEqual(goal(.daily).target(at: d(7)), 1)
    }
}
