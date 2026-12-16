import XCTest
@testable import FunStreak

/// The sleep check's registration (80% warning and the limit as two events), re-registering only when iOS has something
/// else, the status line, the test window, and the extension's config written at once after "Going to bed".
final class ScreenTimeArmTests: XCTestCase {
    func testSleepPlanHasTheWarningAndTheLimitAsTwoEvents() {
        let p = ScreenTimeArm.sleep(SleepSettings(bedtimeMinutes: 23 * 60, wakeMinutes: 7 * 60, thresholdMinutes: 10))
        XCTAssertEqual(p.start, 23 * 3600)
        XCTAssertEqual(p.end, 7 * 3600)
        XCTAssertTrue(p.repeats)
        XCTAssertEqual(p.events, [ScreenLimitWarnings.phoneWarnEvent: 8 * 60, ScreenLimitWarnings.phoneUsedEvent: 10 * 60])
    }

    func testAnOlderRegistrationWithoutTheWarningIsRegisteredAgain() {
        let s = SleepSettings(bedtimeMinutes: 22 * 60 + 30, wakeMinutes: 6 * 60 + 45, thresholdMinutes: 5)
        let expected = ScreenTimeArm.sleep(s)
        XCTAssertTrue(ScreenTimeArm.needsRearm(expected: expected, registered: nil), "nothing registered")
        var old = expected
        old.events = [ScreenLimitWarnings.phoneUsedEvent: 5 * 60]                // before build 145: no 80% warning
        XCTAssertTrue(ScreenTimeArm.needsRearm(expected: expected, registered: old))
        var moved = expected
        moved.start = 23 * 3600                                                    // bedtime changed elsewhere
        XCTAssertTrue(ScreenTimeArm.needsRearm(expected: expected, registered: moved))
        XCTAssertFalse(ScreenTimeArm.needsRearm(expected: expected, registered: expected), "the same one is left alone (no reset of the count)")
        // A reading that never matches is registered once a day at most, never on every open.
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let armed = (plan: ScreenTimeArm.key(expected), at: t)
        XCTAssertFalse(ScreenTimeArm.needsRearm(expected: expected, registered: old, lastArmed: armed, now: t.addingTimeInterval(3600)))
        XCTAssertTrue(ScreenTimeArm.needsRearm(expected: expected, registered: old, lastArmed: armed, now: t.addingTimeInterval(21 * 3600)))
        XCTAssertTrue(ScreenTimeArm.needsRearm(expected: expected, registered: old, lastArmed: (plan: "other", at: t), now: t.addingTimeInterval(60)),
                      "a changed plan is registered at once")
    }

    func testLimitPlanIsTheSameAsBefore() {
        let p = ScreenTimeArm.limit(15)
        XCTAssertEqual(p.start, 4 * 3600)
        XCTAssertEqual(p.end, 3 * 3600 + 59 * 60 + 59)
        XCTAssertEqual(p.events, [ScreenLimitWarnings.overEvent: 15 * 60 + 1, ScreenLimitWarnings.warnEvent: 12 * 60])
        // What an older build registered reads back as the same plan, so no re-registration (and no reset) on open.
        XCTAssertEqual(ScreenTimeArm.seconds(DateComponents(minute: 15, second: 1)), 15 * 60 + 1)
        XCTAssertEqual(ScreenTimeArm.seconds(DateComponents(hour: 3, minute: 59, second: 59)), p.end)
        XCTAssertEqual(ScreenTimeArm.seconds(ScreenTimeArm.components(60 * 60 + 1)), 3601)
    }

    func testTestWindowIs15MinutesAndWrapsMidnight() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let late = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 23, minute: 50))!
        let p = ScreenTimeArm.test(now: late, calendar: cal)
        XCTAssertEqual(p.start, (23 * 60 + 50) * 60)
        XCTAssertEqual(p.end, 6 * 60, "00:06 the next day (16 minutes)")
        XCTAssertFalse(p.repeats)
        XCTAssertEqual(p.events, [ScreenLimitWarnings.testEvent: 60])
    }

    func testStatusSaysTheExactReason() {
        XCTAssertEqual(ScreenTimeArm.status(authorized: false, chosen: 3, registered: true, limitMinutes: 10), .noAccess)
        XCTAssertEqual(ScreenTimeArm.status(authorized: true, chosen: 0, registered: false, limitMinutes: 10), .noApps)
        XCTAssertEqual(ScreenTimeArm.status(authorized: true, chosen: 2, registered: false, limitMinutes: 10), .notRegistered)
        XCTAssertEqual(ScreenTimeArm.status(authorized: true, chosen: 2, registered: true, limitMinutes: 10), .on(chosen: 2, limitMinutes: 10))
        XCTAssertTrue(ScreenTimeArm.text(.on(chosen: 2, limitMinutes: 10)).contains("10"))
    }

    /// Build 153: "Going to bed" after the phone was already used past the limit tonight asks first; "Tap anyway" taps.
    @MainActor func testGoingToBedAfterTheLimitAsksFirst() {
        let nights = InMemoryNightStore()
        let model = AppModel(repository: InMemoryRepository(), nightStore: nights, screenTime: NoScreenTime())
        let h = model.addHabit(name: "Sleep", emoji: "😴", sleep: SleepSettings())
        let tonight = model.dayKey(for: h.id)
        XCTAssertFalse(model.sleepAlreadyFailedTonight(h.id))
        nights.markFailed(tonight.start(in: model.timeZone), habit: h.id)
        XCTAssertTrue(model.sleepAlreadyFailedTonight(h.id))
        model.toggleToday(habit: h.id)
        XCTAssertEqual(model.sleepTapWarning, h.id, "asks first")
        XCTAssertFalse(model.isCheckedInToday(habit: h.id), "no tap yet")
        model.toggleToday(habit: h.id, confirmed: true)
        XCTAssertTrue(model.data.results.contains { $0.habitID == h.id && $0.day == tonight && $0.status != .none }, "Tap anyway taps")
        // The extension's config has the not-tapped-yet words.
        AppModel.writesExtensionConfig = true
        defer { AppModel.writesExtensionConfig = false; ScreenLimitWarnings.remove(habit: h.id) }
        model.writeLimitWarningConfigs()
        XCTAssertNotNil(ScreenLimitWarnings.load(habit: h.id)?.unlit)
    }

    /// "Going to bed" lights the fire for the extension in the same change, not after a delayed refresh the locked phone never ran.
    @MainActor func testGoingToBedLightsTheFireForTheExtensionAtOnce() {
        AppModel.writesExtensionConfig = true
        defer { AppModel.writesExtensionConfig = false }
        let model = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime())
        let h = model.addHabit(name: "Sleep", emoji: "😴", sleep: SleepSettings())
        defer { ScreenLimitWarnings.remove(habit: h.id) }
        model.toggleToday(habit: h.id)
        let tonight = model.dayKey(for: h.id)
        XCTAssertEqual(ScreenLimitWarnings.load(habit: h.id)?.litDays?.contains(tonight), true)
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.warn, day: tonight, config: ScreenLimitWarnings.load(habit: h.id),
                                                     alreadyPosted: [], overDay: false), "the 80% note may post tonight")
    }
}
