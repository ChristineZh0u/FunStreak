import XCTest
@testable import FunStreak

/// Pure rules for the "did you forget to tap in?" prompt and streak exceptions.
final class MissedDayTests: XCTestCase {
    private func d(_ day: Int, _ month: Int = 3, _ year: Int = 2026) -> LocalDay { LocalDay(year: year, month: month, day: day) }
    private func days(_ ds: [Int]) -> Set<LocalDay> { Set(ds.map { d($0) }) }

    // MARK: MissedDayRules

    func testAsksWhenYesterdayMissedAfterAStreak() {
        // Checked in 7,8,9; today is 11, so the 10th was missed. Streak going into the 10th was 3.
        let out = MissedDayRules.outcome(successDays: days([7, 8, 9]), previousDay: d(10), today: d(11),
                                         firstDay: d(7), createdDay: d(7), alreadyAsked: false, phoneKnowsMiss: false)
        XCTAssertEqual(out, .init(ask: true, lostStreak: 3))
    }

    func testBrandNewHabitIsNeverAsked() {
        // Created today, no history before today.
        let out = MissedDayRules.outcome(successDays: [], previousDay: d(10), today: d(11),
                                         firstDay: nil, createdDay: d(11), alreadyAsked: false, phoneKnowsMiss: false)
        XCTAssertFalse(out.ask)
    }

    func testHabitBornYesterdayWithNoStreakNotAsked() {
        // First (and only) day is the 10th, nothing before it: streak going in is 0.
        let out = MissedDayRules.outcome(successDays: [], previousDay: d(10), today: d(11),
                                         firstDay: d(10), createdDay: d(10), alreadyAsked: false, phoneKnowsMiss: false)
        XCTAssertFalse(out.ask)
    }

    func testAlreadyAskedNotAskedAgain() {
        let out = MissedDayRules.outcome(successDays: days([7, 8, 9]), previousDay: d(10), today: d(11),
                                         firstDay: d(7), createdDay: d(7), alreadyAsked: true, phoneKnowsMiss: false)
        XCTAssertFalse(out.ask)
    }

    func testPhoneAlreadyKnowsSleepMissNotAsked() {
        // A sleep night the phone settled as failed (Screen Time) is never asked about.
        let out = MissedDayRules.outcome(successDays: days([7, 8, 9]), previousDay: d(10), today: d(11),
                                         firstDay: d(7), createdDay: d(7), alreadyAsked: false, phoneKnowsMiss: true)
        XCTAssertFalse(out.ask)
    }

    func testAlreadyDoneYesterdayNotAsked() {
        let out = MissedDayRules.outcome(successDays: days([7, 8, 9, 10]), previousDay: d(10), today: d(11),
                                         firstDay: d(7), createdDay: d(7), alreadyAsked: false, phoneKnowsMiss: false)
        XCTAssertFalse(out.ask)
    }

    func testAcrossDaylightSavingChange() {
        // US clocks jumped forward on 2026-03-08. The 7th, 8th, 9th count; the 10th is missed.
        let out = MissedDayRules.outcome(successDays: days([7, 8, 9]), previousDay: d(10), today: d(11),
                                         firstDay: d(7), createdDay: d(7), alreadyAsked: false, phoneKnowsMiss: false)
        XCTAssertEqual(out.lostStreak, 3)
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
