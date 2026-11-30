import XCTest
@testable import FunStreak

final class SleepSettlerTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    private var settler: SleepSettler { SleepSettler(calendar: cal) }
    private let settings = SleepSettings()   // bed 23:00, wake 07:00

    private func date(_ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))!
    }
    private func outcome(night: Date, checkedIn: Bool = true, failed: Set<Date> = [], ended: Set<Date> = [], now: Date) -> SleepOutcome {
        settler.outcome(night: night, checkedIn: checkedIn, settings: settings, failed: failed, ended: ended, now: now)
    }

    func testEventFiredMeansFailed() {
        let night = date(3, 10)
        XCTAssertEqual(outcome(night: night, failed: [night], ended: [night], now: date(3, 11, 8)), .failed)
    }

    func testFailureShowsAtOnceBeforeMorning() {
        let night = date(3, 10)
        XCTAssertEqual(outcome(night: night, failed: [night], now: date(3, 11, 0, 30)), .failed)
    }

    func testIntervalEndedCleanPasses() {
        let night = date(3, 10)
        XCTAssertEqual(outcome(night: night, ended: [night], now: date(3, 11, 8)), .passed)
    }

    func testNoDataIsPending() {
        XCTAssertEqual(outcome(night: date(3, 10), now: date(3, 11, 8)), .pending)
    }

    func testNotSettledBeforeWakeTime() {
        let night = date(3, 10)
        XCTAssertEqual(outcome(night: night, ended: [night], now: date(3, 11, 6, 59)), .pending)
        XCTAssertEqual(outcome(night: night, ended: [night], now: date(3, 11, 7, 0)), .passed)
    }

    func testNoBedtimeTapIsNotCheckedIn() {
        XCTAssertEqual(outcome(night: date(3, 10), checkedIn: false, now: date(3, 11, 8)), .notCheckedIn)
    }

    func testSettleTimeAcrossSpringForwardDST() {
        // US clocks jump 02:00 -> 03:00 on 2026-03-08. The night of 03-07 is 7 real hours long.
        let settle = settler.settleTime(night: date(3, 7), settings: settings)
        XCTAssertEqual(settle, date(3, 8, 7, 0))
        XCTAssertEqual(settle.timeIntervalSince(date(3, 7, 23, 0)), 7 * 3600)
        XCTAssertEqual(outcome(night: date(3, 7), ended: [date(3, 7)], now: date(3, 8, 6, 59)), .pending)
        XCTAssertEqual(outcome(night: date(3, 7), ended: [date(3, 7)], now: date(3, 8, 7, 0)), .passed)
    }

    func testSettleTimeAcrossFallBackDST() {
        // Clocks go back on 2026-11-01. The night of 10-31 is 9 real hours long.
        let settle = settler.settleTime(night: date(10, 31), settings: settings)
        XCTAssertEqual(settle, date(11, 1, 7, 0))
        XCTAssertEqual(settle.timeIntervalSince(date(10, 31, 23, 0)), 9 * 3600)
    }

    func testOnlySettledPassesCountTowardTheStreak() {
        let nights = [date(3, 8), date(3, 9), date(3, 10)]
        let passed = settler.passedNights(checkIns: nights, settings: settings,
                                          failed: [date(3, 9)], ended: [date(3, 8), date(3, 10)], now: date(3, 11, 8))
        XCTAssertEqual(Set(passed), [date(3, 8), date(3, 10)])
        // A failed night breaks the chain in the existing streak rules.
        let calc = StreakCalculator(calendar: cal)
        XCTAssertEqual(calc.currentStreak(checkIns: passed, today: date(3, 11, 8)), 1)
    }

    func testStreakKeepsTonightPendingOutOfTheCount() {
        // Went to bed tonight (03-10), the earlier two nights are settled clean.
        let passed = settler.passedNights(checkIns: [date(3, 8), date(3, 9), date(3, 10)], settings: settings,
                                          failed: [], ended: [date(3, 8), date(3, 9)], now: date(3, 10, 23, 30))
        XCTAssertEqual(StreakCalculator(calendar: cal).currentStreak(checkIns: passed, today: date(3, 10, 23, 30)), 2)
    }

    func testNightStoreRoundTripsDayKeys() {
        let store = InMemoryNightStore()
        let habit = UUID()
        store.markFailed(date(3, 9), habit: habit)
        XCTAssertTrue(store.failedNights(habit: habit).contains(date(3, 9)))
        XCTAssertTrue(store.failedNights(habit: UUID()).isEmpty)   // per habit
        XCTAssertEqual(DayKey.string(date(3, 9, 23, 59), calendar: cal), "2026-03-09")
        XCTAssertEqual(DayKey.date("2026-03-09", calendar: cal), date(3, 9))
    }

    func testModelSettlesSleepHabitFromStore() {
        let store = InMemoryNightStore()
        var clock = date(3, 10, 23, 30)
        let model = AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: cal),
                             nightStore: store, screenTime: NoScreenTime(), now: { clock })
        let habit = model.addHabit(name: "Sleep", emoji: "😴", sleep: SleepSettings())
        model.toggleToday(habit: habit.id)                     // going to bed on 03-10
        XCTAssertEqual(model.sleepStatus(habit: habit.id), .pending)
        XCTAssertEqual(model.current(habit: habit.id), 0)
        store.markEnded(date(3, 10), habit: habit.id)
        clock = date(3, 11, 7, 30)                              // morning
        XCTAssertEqual(model.sleepStatus(habit: habit.id), .passed)
        XCTAssertEqual(model.current(habit: habit.id), 1)
        store.markFailed(date(3, 10), habit: habit.id)            // phone used
        XCTAssertEqual(model.sleepStatus(habit: habit.id), .failed)
        XCTAssertEqual(model.current(habit: habit.id), 0)
    }
}
