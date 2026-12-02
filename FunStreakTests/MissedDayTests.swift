import XCTest
@testable import FunStreak

/// Pure rules for the "did you forget to tap in?" prompt and streak exceptions.
final class MissedDayTests: XCTestCase {
    private func d(_ day: Int, _ month: Int = 3, _ year: Int = 2026) -> LocalDay { LocalDay(year: year, month: month, day: day) }
    private func days(_ ds: [Int]) -> Set<LocalDay> { Set(ds.map { d($0) }) }
    private func days(_ ds: [(Int, Int)]) -> Set<LocalDay> { Set(ds.map { d($0.0, $0.1) }) }

    // MARK: MissedDayRules

    private func dayBased(_ success: [Int], today: Int, first: Int?, created: Int,
                          asked: [Int] = [], phoneKnowsMiss: Bool = false, schedule: Schedule = .daily) -> MissedDayRules.Outcome {
        MissedDayRules.dayBased(schedule: schedule, successDays: days(success), today: d(today),
                                firstDay: first.map { d($0) }, createdDay: d(created),
                                asked: days(asked), phoneKnowsMiss: phoneKnowsMiss, excusedDays: [])
    }

    func testAsksWhenYesterdayMissedAfterAStreak() {
        // Checked in 7,8,9; today is 11, so the 10th was missed. Streak going into the 10th was 3.
        let out = dayBased([7, 8, 9], today: 11, first: 7, created: 7)
        XCTAssertTrue(out.ask)
        XCTAssertEqual(out.lostStreak, 3)
        XCTAssertEqual(out.missedDay, d(10))
    }

    func testBrandNewHabitIsNeverAsked() {
        XCTAssertFalse(dayBased([], today: 11, first: nil, created: 11).ask)
    }

    func testHabitBornYesterdayWithNoStreakNotAsked() {
        XCTAssertFalse(dayBased([], today: 11, first: 10, created: 10).ask)
    }

    func testAlreadyAskedNotAskedAgain() {
        XCTAssertFalse(dayBased([7, 8, 9], today: 11, first: 7, created: 7, asked: [10]).ask)
    }

    func testPhoneAlreadyKnowsSleepMissNotAsked() {
        XCTAssertFalse(dayBased([7, 8, 9], today: 11, first: 7, created: 7, phoneKnowsMiss: true).ask)
    }

    func testAlreadyDoneYesterdayNotAsked() {
        XCTAssertFalse(dayBased([7, 8, 9, 10], today: 11, first: 7, created: 7).ask)
    }

    func testAcrossDaylightSavingChange() {
        XCTAssertEqual(dayBased([7, 8, 9], today: 11, first: 7, created: 7).lostStreak, 3)
    }

    func testWeekdayScheduleSkipsOffDays() {
        // Mon/Wed/Fri. 2026-03-09 is Mon, 11 Wed, 13 Fri. Done 9 and 11; today Sat 14. Most recent due = Fri 13, missed.
        let out = dayBased([9, 11], today: 14, first: 9, created: 9, schedule: .weekdays([2, 4, 6]))
        XCTAssertTrue(out.ask)
        XCTAssertEqual(out.missedDay, d(13))   // Friday, not Sat/Thu
        XCTAssertEqual(out.lostStreak, 2)      // Mon + Wed in a row (off days skipped)
    }

    func testWeekdayNonDueDayNeverAsked() {
        // Today Thu 12 (not due). Most recent due before it is Wed 11, which was done -> no ask.
        let out = dayBased([9, 11], today: 12, first: 9, created: 9, schedule: .weekdays([2, 4, 6]))
        XCTAssertFalse(out.ask)
    }

    func testEveryNDaysMissedDueDay() {
        // Every 3 days from the 1st: due on 1,4,7,10. Done 1,4,7; today 11; due day 10 missed.
        let out = MissedDayRules.dayBased(schedule: .everyNDays(n: 3, start: d(1)), successDays: days([1, 4, 7]),
                                          today: d(11), firstDay: d(1), createdDay: d(1), asked: [], phoneKnowsMiss: false, excusedDays: [])
        XCTAssertTrue(out.ask)
        XCTAssertEqual(out.missedDay, d(10))
        XCTAssertEqual(out.lostStreak, 3)
    }

    func testTimesPerWeekMissedWeek() {
        // 3x/week, Sunday-first weeks. Week of Mar 1-7 (Sun 1): done 1,2,3 (met). Week Mar 8-14: done 8 only (not met).
        // Today Mar 15 (new week). The missed week is Mar 8-14; last day Mar 14; streak before = 1 week.
        let out = MissedDayRules.timesPerPeriod(period: .week, target: 3, successDays: days([1, 2, 3, 8]), today: d(15),
                                                firstWeekday: 1, firstDay: d(1), createdDay: d(1), asked: [])
        XCTAssertTrue(out.ask)
        XCTAssertEqual(out.missedDay, d(14))
        XCTAssertEqual(out.lostStreak, 1)
    }

    func testTimesPerMonthMissedMonth() {
        // 2x/month. Jan met (5,6); Feb done only 1 (missed); today Mar 2. Missed period Feb; last day Feb 28.
        let success = days([(5, 1), (6, 1), (10, 2)])
        let out = MissedDayRules.timesPerPeriod(period: .month, target: 2, successDays: success,
                                                today: d(2, 3), firstWeekday: 1, firstDay: d(5, 1),
                                                createdDay: d(5, 1), asked: [])
        XCTAssertTrue(out.ask)
        XCTAssertEqual(out.missedDay, LocalDay(year: 2026, month: 2, day: 28))
        XCTAssertEqual(out.lostStreak, 1)   // January was met
    }

    func testExcusedDayLowersMissedMonthTarget() {
        // 2x/month, Feb done 1 but one Feb day excused -> effective target 1 -> met -> not a miss.
        let out = MissedDayRules.timesPerPeriod(period: .month, target: 2, successDays: days([(5, 1), (6, 1), (10, 2)]),
                                                today: d(2, 3), firstWeekday: 1, firstDay: d(5, 1), createdDay: d(5, 1),
                                                asked: [], excusedDays: days([(20, 2)]))
        XCTAssertFalse(out.ask)
    }

    // MARK: ExceptionRules

    func testExcusedDaysSpanInclusive() {
        let e = StreakException(habitID: UUID(), startDay: d(10), endDay: d(12), reason: .vacation,
                                requestedAt: .now, timeZoneID: "UTC")
        let set = ExceptionRules.excusedDays([e], habit: e.habitID)
        XCTAssertEqual(set, days([10, 11, 12]))
    }

    func testOnlyApprovedCount() {
        let h = UUID()
        let pending = StreakException(habitID: h, startDay: d(10), endDay: d(10), reason: .sick,
                                      state: .pending, requestedAt: .now, timeZoneID: "UTC")
        XCTAssertTrue(ExceptionRules.excusedDays([pending], habit: h).isEmpty)
    }

    func testRollingCap() {
        let h = UUID()
        // 13 excused days inside the 90-day window: one more is allowed, two is not.
        let e = StreakException(habitID: h, startDay: d(1, 2), endDay: d(13, 2), reason: .vacation,
                                requestedAt: .now, timeZoneID: "UTC")
        let today = d(1, 3)
        XCTAssertEqual(ExceptionRules.usedInWindow([e], habit: h, today: today), 13)
        XCTAssertTrue(ExceptionRules.withinCap([e], habit: h, today: today, adding: 1))
        XCTAssertFalse(ExceptionRules.withinCap([e], habit: h, today: today, adding: 2))
    }

    func testOldExcusedDaysFallOutOfWindow() {
        let h = UUID()
        let old = StreakException(habitID: h, startDay: d(1, 1, 2025), endDay: d(14, 1, 2025), reason: .vacation,
                                  requestedAt: .now, timeZoneID: "UTC")
        // A year later none of those days are in the 90-day window.
        XCTAssertEqual(ExceptionRules.usedInWindow([old], habit: h, today: d(1, 6, 2026)), 0)
    }

    func testPlannedBreakValidation() {
        let h = UUID()
        let today = d(10)
        XCTAssertNil(ExceptionRules.validateBreak(start: d(11), end: d(14), today: today, exceptions: [], habit: h))
        XCTAssertEqual(ExceptionRules.validateBreak(start: d(14), end: d(11), today: today, exceptions: [], habit: h), .backwards)
        XCTAssertEqual(ExceptionRules.validateBreak(start: d(9), end: d(9), today: today, exceptions: [], habit: h), .inThePast)
        // 15 days is too long.
        XCTAssertEqual(ExceptionRules.validateBreak(start: d(11), end: d(25), today: today, exceptions: [], habit: h), .tooLong)
        // Starting 61 days ahead is too far.
        XCTAssertEqual(ExceptionRules.validateBreak(start: today.adding(61), end: today.adding(61), today: today, exceptions: [], habit: h), .tooFarAhead)
    }

    func testPlannedBreakOverCap() {
        let h = UUID()
        let today = d(10)
        let used = StreakException(habitID: h, startDay: today.adding(-5), endDay: today.adding(-1), reason: .vacation,
                                   requestedAt: .now, timeZoneID: "UTC")  // 5 days used
        // 10 more would be 15 > 14.
        XCTAssertEqual(ExceptionRules.validateBreak(start: d(11), end: d(20), today: today, exceptions: [used], habit: h), .overCap)
    }

    func testCanRequestDay() {
        let today = d(10)
        XCTAssertTrue(ExceptionRules.canRequestDay(d(9), today: today))   // yesterday
        XCTAssertTrue(ExceptionRules.canRequestDay(d(10), today: today))  // today
        XCTAssertTrue(ExceptionRules.canRequestDay(d(40), today: today))  // within 60 days
        XCTAssertFalse(ExceptionRules.canRequestDay(d(8), today: today))  // two days ago: too old
        XCTAssertFalse(ExceptionRules.canRequestDay(today.adding(61), today: today)) // too far ahead
    }
}
