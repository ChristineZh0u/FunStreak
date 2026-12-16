import XCTest
@testable import FunStreak

/// "The fire tells the story": the sleep night result, the violation flag the Screen Time extension writes, the notes it posts,
/// and the unit after a weekly streak number.
final class FireDiesTests: XCTestCase {
    private func d(_ n: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: n) }
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Sleep result and reasons

    func testSleepNightResultAndItsReasons() {
        func make(due: Bool = true, tapped: Bool = true, _ o: SleepOutcome, excused: Bool = false, access: Bool = true, streak: Bool = true) -> SleepNightResult? {
            SleepNightResult.make(due: due, tapped: tapped, outcome: o, excused: excused, accessOn: access, hadStreak: streak)
        }
        XCTAssertEqual(make(.passed), .counted)
        XCTAssertEqual(make(.failed), .notCounted(.phoneUse))
        XCTAssertEqual(make(tapped: false, .notCheckedIn), .notCounted(.notTapped))
        XCTAssertNil(make(tapped: false, .notCheckedIn, streak: false), "never had a streak: nothing to say")
        XCTAssertEqual(make(.pending, access: false), .notCounted(.accessOff))
        XCTAssertNil(make(.pending), "still being checked")
        XCTAssertEqual(make(tapped: false, .notCheckedIn, excused: true), .excused)
        XCTAssertEqual(make(.failed, excused: true), .excused, "a break covers a failed night")
        XCTAssertEqual(make(.passed, excused: true), .counted, "a passed night still counts")
        XCTAssertNil(make(due: false, .passed))
        for r in [SleepNightResult.counted, .excused, .notCounted(.phoneUse), .notCounted(.notTapped), .notCounted(.accessOff)] {
            XCTAssertFalse(r.line.isEmpty)
        }
    }

    // MARK: The violation flag

    func testViolationIsStoredOncePerDayAndShownOnce() {
        let f = FireViolations(defaults: UserDefaults(suiteName: "FireDies-\(UUID())"))
        let habit = UUID()
        f.record(d(10), at: at, habit: habit)
        f.record(d(10), at: at.addingTimeInterval(500), habit: habit)
        XCTAssertEqual(f.all(habit: habit), [d(10): at], "the first time counts")
        XCTAssertTrue(f.shown(habit: habit).isEmpty)
        f.markShown(d(10), habit: habit)
        XCTAssertEqual(f.shown(habit: habit), [d(10)])
    }

    func testTheDyingFirePlaysOncePerViolationAndOnlyForALitFire() {
        let v: [LocalDay: Date] = [d(10): at]
        func pending(shown: Set<LocalDay> = [], today: LocalDay = LocalDay(year: 2026, month: 12, day: 10), lit: FireViolations.Lit,
                     excused: Bool = false) -> LocalDay? {
            FireViolations.pending(violations: v, shown: shown, today: today, lit: { _ in lit }, excused: { _ in excused })
        }
        XCTAssertEqual(pending(lit: .always), d(10), "a limit day: lit all day")
        XCTAssertEqual(pending(lit: .at(at.addingTimeInterval(-60))), d(10), "tapped before the phone use")
        XCTAssertNil(pending(lit: .at(at.addingTimeInterval(60))), "tapped after: no fire to kill")
        XCTAssertNil(pending(lit: .never), "never tapped")
        XCTAssertNil(pending(shown: [d(10)], lit: .always), "once per violation, not on every open")
        XCTAssertNil(pending(lit: .always, excused: true), "a break day")
        XCTAssertEqual(pending(today: d(11), lit: .always), d(10), "opened the next morning: still shown once")
        XCTAssertNil(pending(today: d(12), lit: .always), "an old one is not replayed")
    }

    // MARK: The extension's notes

    private func config(enabled: Bool = true, quiet: [LocalDay] = [], lit: [LocalDay]? = nil, streak: Bool = true) -> ScreenLimitWarnings.Config {
        var c = ScreenLimitWarnings.Config(enabled: enabled, warnTitle: "w", warnBody: "wb", overTitle: "o", overBody: "ob", quietDays: quiet)
        c.litDays = lit
        c.result = .init(countedTitle: "yes", countedBody: "Streak 4", missedTitle: "no", phoneBody: "phone", notTappedBody: "tap", hadStreak: streak)
        return c
    }

    func testNoFireNoNote() {
        let c = config(lit: [d(9)])
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.warn, day: d(9), config: c, alreadyPosted: [], overDay: false))
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: d(10), config: c, alreadyPosted: [], overDay: false), "not tapped: never lit")
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.over, day: d(10), config: config(lit: nil), alreadyPosted: [], overDay: false), "limit habit: lit")
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: d(9), config: config(quiet: [d(9)], lit: [d(9)]), alreadyPosted: [], overDay: false))
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: d(9), config: config(enabled: false, lit: [d(9)]), alreadyPosted: [], overDay: false))
    }

    /// Build 153: before "Going to bed" the notes still come (the night fails all the same), with their own words, once a night,
    /// never on a break or non-due night, never with the switch off.
    func testNotTappedYetStillGetsItsOwnNotes() {
        var c = config(lit: [d(9)])
        c.unlit = .init(warnTitle: "uw", warnBody: "uwb", overTitle: "uo", overBody: "uob")
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.warn, day: d(10), config: c, alreadyPosted: [], overDay: false))
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.over, day: d(10), config: c, alreadyPosted: [], overDay: false))
        XCTAssertEqual(ScreenLimitWarnings.text(.over, day: d(10), config: c).title, "uo", "not tapped: its own words")
        XCTAssertEqual(ScreenLimitWarnings.text(.warn, day: d(10), config: c).body, "uwb")
        XCTAssertEqual(ScreenLimitWarnings.text(.over, day: d(9), config: c).title, "o", "tapped: the fire words")
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: d(10), config: c,
                                                     alreadyPosted: [ScreenLimitWarnings.postedKey(.over, d(10))], overDay: false), "once a night")
        var quiet = c; quiet.quietDays = [d(10)]
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: d(10), config: quiet, alreadyPosted: [], overDay: false), "break or not due")
        var off = c; off.enabled = false
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: d(10), config: off, alreadyPosted: [], overDay: false), "switch off")
        XCTAssertEqual(ScreenLimitWarnings.text(.over, day: d(10), config: config(lit: nil)).title, "o", "a limit habit is always lit")
    }

    func testTheMorningNote() {
        let c = config(lit: [d(9)])
        func note(_ night: LocalDay, failed: Bool = false, cfg: ScreenLimitWarnings.Config? = nil, posted: Set<String> = []) -> String? {
            ScreenLimitWarnings.morningNote(night: night, config: cfg ?? c, failed: failed, alreadyPosted: posted).map { "\($0.title)|\($0.body)" }
        }
        XCTAssertEqual(note(d(9)), "yes|Streak 4", "tapped and under the limit")
        XCTAssertEqual(note(d(9), failed: true), "no|phone")
        XCTAssertEqual(note(d(8)), "no|tap", "a streak was lost: nobody tapped")
        XCTAssertNil(note(d(8), cfg: config(lit: [d(9)], streak: false)), "no streak, nothing to say")
        XCTAssertNil(note(d(9), cfg: config(quiet: [d(9)], lit: [d(9)])), "a break night")
        XCTAssertNil(note(d(9), cfg: config(enabled: false, lit: [d(9)])), "switch off")
        XCTAssertNil(note(d(9), posted: [ScreenLimitWarnings.postedKey(.result, d(9))]), "once")
    }

    func testTheNoteTextsAreExactAndPrivate() {
        // The exact words Christine chose, in English; the Chinese ones are short and have no call to action either.
        XCTAssertEqual(L10n.string("Your fire went out 💨", language: .en), "Your fire went out 💨")
        XCTAssertEqual(L10n.string("Limit passed.", language: .en), "Limit passed.")
        XCTAssertEqual(L10n.string("Your fire is about to go out 🔥", language: .en), "Your fire is about to go out 🔥")
        XCTAssertFalse(L10n.string("Limit passed.", language: .zhHans).contains("Fun Streak"))
    }

    func testAConfigFromBeforeStillDecodes() throws {
        let old = #"{"enabled":true,"warnTitle":"a","warnBody":"b","overTitle":"c","overBody":"d","quietDays":["2026-12-09"]}"#
        let c = try JSONDecoder().decode(ScreenLimitWarnings.Config.self, from: Data(old.utf8))
        XCTAssertNil(c.litDays); XCTAssertNil(c.result)
    }

    func testSleepWarnsAtEightyPercentOfTheAllowedUse() {
        XCTAssertEqual(SleepSettings.thresholdChoices.compactMap(ScreenLimitWarnings.warnMinutes), [4, 8, 12])
    }

    // MARK: The unit after the flame number

    func testTheGroupStreakGetsTheSameFlame() {
        XCTAssertEqual(StreakMark.groupEmoji(streak: 8, paused: false), "🔥")
        XCTAssertEqual(StreakMark.groupEmoji(streak: 100, paused: false), "💯")
        XCTAssertEqual(StreakMark.groupEmoji(streak: 101, paused: false), "🔥", "🔥 again after 100")
        XCTAssertNil(StreakMark.groupEmoji(streak: 0, paused: false), "no flame at 0")
        XCTAssertNil(StreakMark.groupEmoji(streak: 8, paused: true), "no flame while paused")
        XCTAssertEqual(StreakMark.groupText("8 days", streak: 8, paused: false), "🔥 8 days")
        XCTAssertEqual(StreakMark.groupText("3 weeks", streak: 3, paused: false), "🔥 3 weeks")
        XCTAssertEqual(StreakMark.groupText("0 days", streak: 0, paused: false), "0 days")
        XCTAssertEqual(StreakMark.groupText("8 days", streak: 8, paused: true), "8 days")
    }

    func testWeeklyStreaksShowTheirUnit() {
        XCTAssertEqual(StreakMark.flame.text(streak: 12), StreakMark.showsStreakNumber ? "🔥 12" : "🔥")
        guard StreakMark.showsStreakNumber else { return }
        XCTAssertEqual(StreakMark.flame.text(streak: 4, unit: .week), "🔥 4w")
        XCTAssertEqual(StreakMark.flame.text(streak: 3, unit: .month), "🔥 3mo")
        XCTAssertEqual(StreakMark.hundred.text(streak: 100, unit: .day), "💯 100")
        XCTAssertEqual(StreakMark.hourglass.text(streak: 4, unit: .week), "⌛")
        XCTAssertEqual(StreakMark.flame.accessibility(name: "Mia", streak: 4, unit: .week), tr("\("Mia"), checked in, \(streakPhrase(4, .week))"))
    }
}
