import XCTest
@testable import FunStreak

/// Pure schedule rules: due days, day-based streaks, week streaks, DST and week boundaries.
final class ScheduleTests: XCTestCase {
    private func d(_ day: Int, _ month: Int = 3, _ year: Int = 2026) -> LocalDay { LocalDay(year: year, month: month, day: day) }
    private func days(_ ds: [(Int, Int)]) -> Set<LocalDay> { Set(ds.map { d($0.0, $0.1) }) }
    private func days(_ ds: [Int]) -> Set<LocalDay> { Set(ds.map { d($0) }) }

    func testDailyAlwaysDue() {
        XCTAssertTrue(Schedule.daily.isDue(d(10)))
    }

    func testWeekdaysDue() {
        let s = Schedule.weekdays([2, 4, 6])   // Mon, Wed, Fri
        XCTAssertTrue(s.isDue(d(9)))           // Mon
        XCTAssertFalse(s.isDue(d(10)))         // Tue
        XCTAssertTrue(s.isDue(d(13)))          // Fri
        XCTAssertFalse(s.isDue(d(14)))         // Sat
    }

    func testEveryNDue() {
        let s = Schedule.everyNDays(n: 3, start: d(1))
        XCTAssertTrue(s.isDue(d(1)))
        XCTAssertTrue(s.isDue(d(4)))
        XCTAssertFalse(s.isDue(d(5)))
        XCTAssertTrue(s.isDue(d(10)))
        XCTAssertFalse(s.isDue(d(1, 2)))       // before start? no, Feb 1 < Mar 1 -> not due
    }

    func testDayBasedStreakSkipsOffDays() {
        // Mon/Wed/Fri. Done Mon 9, Wed 11, Fri 13. Today Sat 14. Streak = 3 due occurrences in a row.
        let s = Schedule.weekdays([2, 4, 6])
        XCTAssertEqual(ScheduleStreak.dayBased(s, success: days([9, 11, 13]), today: d(14), firstDay: d(9)), 3)
    }

    func testDayBasedStreakBreaksOnMissedDueDay() {
        // Missed Wed 11; done Mon 9, Fri 13. Today Sat 14. Streak counts only Fri = 1.
        let s = Schedule.weekdays([2, 4, 6])
        XCTAssertEqual(ScheduleStreak.dayBased(s, success: days([9, 13]), today: d(14), firstDay: d(9)), 1)
    }

    func testEveryNStreakAcrossDST() {
        // US DST forward 2026-03-08. Every 2 days from Mar 5: due 5,7,9,11. Done all; today 12.
        let s = Schedule.everyNDays(n: 2, start: d(5))
        XCTAssertEqual(ScheduleStreak.dayBased(s, success: days([5, 7, 9, 11]), today: d(12), firstDay: d(5)), 4)
    }

    func testBonusTapDoesNotChangeDayBasedStreak() {
        // Mon/Wed/Fri; a bonus tap on the off-day Tue 10 does not add to the streak: Mon+Wed still count as 2.
        let s = Schedule.weekdays([2, 4, 6])
        XCTAssertEqual(ScheduleStreak.dayBased(s, success: days([9, 10, 11]), today: d(11), firstDay: d(9)), 2)
        // Bonus taps on off days only, with no due day done: streak is 0.
        XCTAssertEqual(ScheduleStreak.dayBased(s, success: days([10, 12]), today: d(12), firstDay: d(10)), 0)
    }

    func testWeekStreakSundayFirst() {
        XCTAssertEqual(ScheduleStreak.periods(.week, target: 3, success: days([1, 2, 3, 8, 9, 10]), today: d(14),
                                              firstWeekday: 1, firstDay: d(1)), 2)
    }

    func testWeekStreakMondayFirst() {
        // Monday-first weeks (firstWeekday 2). Week Mar 2-8: 2,3,4 met. Week 9-15: 9,10,11 met. Today Sun 15.
        XCTAssertEqual(ScheduleStreak.periods(.week, target: 3, success: days([2, 3, 4, 9, 10, 11]), today: d(15),
                                              firstWeekday: 2, firstDay: d(2)), 2)
    }

    func testCurrentWeekUnmetDoesNotBreak() {
        XCTAssertEqual(ScheduleStreak.periods(.week, target: 3, success: days([1, 2, 3, 8]), today: d(9),
                                              firstWeekday: 1, firstDay: d(1)), 1)
    }

    func testWeekStreakBreaksOnMissedWeek() {
        XCTAssertEqual(ScheduleStreak.periods(.week, target: 3, success: days([1, 2, 3, 8, 15, 16, 17]), today: d(17),
                                              firstWeekday: 1, firstDay: d(1)), 1)
    }

    func testMonthStreakAndLeapFebruary() {
        // 2x/month. Jan met (5,6), Feb (leap 2026? no—2026 not leap, 28 days) met (10,11), Mar met (3,4). Today Mar 10.
        let s = days([(5, 1), (6, 1), (10, 2), (11, 2), (3, 3), (4, 3)])
        XCTAssertEqual(ScheduleStreak.periods(.month, target: 2, success: s, today: d(10, 3), firstWeekday: 1, firstDay: d(5, 1)), 3)
        // Feb 28 is the last day of Feb 2026 (not a leap year): a tap on Feb 28 counts in February.
        XCTAssertEqual(ScheduleStreak.countInPeriod(.month, success: days([(28, 2)]), anyDayInPeriod: d(15, 2), firstWeekday: 1), 1)
    }

    func testLeapYearFebruaryHas29() {
        // 2024 is a leap year: Feb 29 exists and is the month's last day.
        XCTAssertEqual(Schedule.periodEnd(.month, of: LocalDay(year: 2024, month: 2, day: 10), firstWeekday: 1),
                       LocalDay(year: 2024, month: 2, day: 29))
        XCTAssertEqual(Schedule.periodEnd(.month, of: LocalDay(year: 2026, month: 2, day: 10), firstWeekday: 1),
                       LocalDay(year: 2026, month: 2, day: 28))
    }

    func testYearStreakAndBoundary() {
        // 1x/year. 2024 met (one tap), 2025 met, 2026 met. Today in 2026.
        let s: Set<LocalDay> = [LocalDay(year: 2024, month: 6, day: 1), LocalDay(year: 2025, month: 2, day: 2),
                                LocalDay(year: 2026, month: 1, day: 3)]
        XCTAssertEqual(ScheduleStreak.periods(.year, target: 1, success: s, today: LocalDay(year: 2026, month: 3, day: 1),
                                              firstWeekday: 1, firstDay: LocalDay(year: 2024, month: 6, day: 1)), 3)
        XCTAssertEqual(Schedule.periodEnd(.year, of: LocalDay(year: 2025, month: 7, day: 4), firstWeekday: 1),
                       LocalDay(year: 2025, month: 12, day: 31))
    }

    func testExcuseLowersPeriodTarget() {
        // 3x/week; only 2 done but one day in the week is excused, so the effective target is 2 -> met.
        let success = days([1, 2])
        XCTAssertTrue(ScheduleStreak.periodMet(.week, target: 3, success: success, anyDayInPeriod: d(4),
                                               firstWeekday: 1, excused: days([3])))
        // Two excuses would lower 3 to 1, but never below 1 even with three excuses.
        XCTAssertTrue(ScheduleStreak.periodMet(.week, target: 3, success: days([1]), anyDayInPeriod: d(4),
                                               firstWeekday: 1, excused: days([2, 3, 5])))
        XCTAssertFalse(ScheduleStreak.periodMet(.week, target: 3, success: [], anyDayInPeriod: d(4),
                                                firstWeekday: 1, excused: days([2, 3, 5])))
    }

    func testTargetMetEarlyStillOneStreak() {
        // 2x/week but did 5 taps in the week: still counts as one met week (bonus beyond target counts once).
        XCTAssertEqual(ScheduleStreak.periods(.week, target: 2, success: days([1, 2, 3, 4, 5]), today: d(7),
                                              firstWeekday: 1, firstDay: d(1)), 1)
    }

    func testValidationClampsForgedValues() {
        XCTAssertEqual(Schedule.timesPerPeriod(.week, 99).validated(), .timesPerPeriod(.week, 6))
        XCTAssertEqual(Schedule.timesPerPeriod(.month, 99).validated(), .timesPerPeriod(.month, 28))
        XCTAssertEqual(Schedule.timesPerPeriod(.year, 9999).validated(), .timesPerPeriod(.year, 365))
        XCTAssertEqual(Schedule.everyNDays(n: 999, start: d(1)).validated(), .everyNDays(n: 30, start: d(1)))
        XCTAssertEqual(Schedule.weekdays([0, 8, 2]).validated(), .weekdays([2]))
        XCTAssertEqual(Schedule.weekdays([]).validated(), .daily)
    }

    func testCodableRoundTripAndLegacyDefault() throws {
        for s in [Schedule.daily, .weekdays([2, 4, 6]), .timesPerPeriod(.week, 3),
                  .timesPerPeriod(.month, 10), .timesPerPeriod(.year, 50), .everyNDays(n: 5, start: d(1))] {
            let data = try JSONEncoder().encode(s)
            XCTAssertEqual(try JSONDecoder().decode(Schedule.self, from: data), s)
        }
        // The old single-period "timesPerWeek" tag still decodes to the generic week case.
        let oldWeek = #"{"type":"timesPerWeek","times":3}"#
        XCTAssertEqual(try JSONDecoder().decode(Schedule.self, from: Data(oldWeek.utf8)), .timesPerPeriod(.week, 3))
        // A Habit written before schedules (no "schedule" key) decodes as daily.
        let legacy = #"{"id":"00000000-0000-0000-0000-00000000000E","name":"Run","emoji":"🏃"}"#
        let habit = try JSONDecoder().decode(Habit.self, from: Data(legacy.utf8))
        XCTAssertEqual(habit.schedule, .daily)
    }
}
