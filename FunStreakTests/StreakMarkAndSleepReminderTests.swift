import XCTest
@testable import FunStreak

final class StreakMarkTests: XCTestCase {
    private let deadline = Date(timeIntervalSince1970: 1_800_000_000)

    func testMarkChoice() {
        XCTAssertEqual(StreakMark.mark(checkedIn: true, streak: 12, now: deadline, deadline: deadline), .flame)
        XCTAssertEqual(StreakMark.mark(checkedIn: true, streak: 100, now: deadline, deadline: deadline), .hundred)
        XCTAssertEqual(StreakMark.mark(checkedIn: true, streak: 101, now: deadline, deadline: deadline), .flame, "🔥 again after 100")
        XCTAssertEqual(StreakMark.mark(checkedIn: true, streak: 0, now: deadline, deadline: deadline), .flame)
        let near = deadline.addingTimeInterval(-StreakMark.nearWindow + 60)
        let early = deadline.addingTimeInterval(-StreakMark.nearWindow - 60)
        XCTAssertEqual(StreakMark.mark(checkedIn: false, streak: 5, now: near, deadline: deadline), .hourglass)
        XCTAssertEqual(StreakMark.mark(checkedIn: false, streak: 5, now: early, deadline: deadline), .none)
        XCTAssertEqual(StreakMark.mark(checkedIn: false, streak: 0, now: near, deadline: deadline), .none, "no streak, nothing to lose")
        XCTAssertEqual(StreakMark.mark(checkedIn: false, streak: 5, now: deadline.addingTimeInterval(1), deadline: deadline), .none)
        XCTAssertEqual(StreakMark.milestone(100), "💯")
        XCTAssertEqual(StreakMark.milestone(99), "🔥")
    }

    func testTextAndAccessibility() {
        XCTAssertEqual(StreakMark.flame.text(streak: 12), StreakMark.showsStreakNumber ? "🔥 12" : "🔥")
        XCTAssertEqual(StreakMark.hourglass.text(streak: 12), "⌛")
        XCTAssertEqual(StreakMark.none.text(streak: 12), "")
        XCTAssertEqual(StreakMark.flame.text(streak: 0), "🔥")
        XCTAssertTrue(StreakMark.hundred.accessibility(name: "Mia", streak: 100).contains("100"))
        XCTAssertEqual(StreakMark.hourglass.accessibility(name: "Kai", streak: 3), tr("\("Kai"), streak about to end"))
        XCTAssertEqual(StreakMark.none.accessibility(name: "Lena", streak: 3), tr("\("Lena"), not yet"))
        XCTAssertNotEqual(StreakMark.hourglass.accessibility(name: "Kai", streak: 3), StreakMark.none.accessibility(name: "Kai", streak: 3))
    }
}

final class SleepReminderTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    private let habit = UUID()
    private func d(_ day: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: day) }
    private func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }
    private func plan(_ s: SleepSettings = SleepSettings(), streak: Int = 4, shared: Bool = false, now: Date,
                      night: @escaping (LocalDay) -> SleepReminders.Night = { _ in .init() }) -> [SleepReminders.Reminder] {
        SleepReminders.plan(habitID: habit, settings: s, streak: streak, shared: shared, now: now, calendar: cal, night: night)
    }

    func testBedtimeSoonAndAtRiskTonight() {
        let p = plan(now: at(8, 12)).filter { $0.night == d(8) }
        XCTAssertEqual(p.map(\.kind), [.bedtime, .atRisk])
        XCTAssertEqual(p[0].fireAt, at(8, 22, 30), "30 min before the 23:00 bedtime")
        XCTAssertEqual(p[1].fireAt, at(8, 23))
        XCTAssertEqual(plan(now: at(8, 12)).filter { $0.kind == .bedtime }.count, SleepReminders.nightsAhead)
    }

    func testFollowsTheOwnEditedBedtimeAndAfterMidnight() {
        var s = SleepSettings(); s.bedtimeMinutes = 30          // 00:30, the next date
        let p = plan(s, now: at(8, 12)).filter { $0.night == d(8) }
        XCTAssertEqual(p.first?.fireAt, at(9, 0))
    }

    func testNoAtRiskWithoutAStreakAndNothingPast() {
        XCTAssertFalse(plan(streak: 0, now: at(8, 12)).contains { $0.kind == .atRisk })
        let late = plan(now: at(8, 22, 45)).filter { $0.night == d(8) }
        XCTAssertEqual(late.map(\.kind), [.atRisk], "bedtime-soon already passed")
    }

    func testSkippedOnceTappedOnBreaksAndNonDueNights() {
        let p = plan(now: at(8, 12)) { n in
            var x = SleepReminders.Night()
            x.tapped = n == LocalDay(year: 2026, month: 12, day: 8)
            x.onBreak = n == LocalDay(year: 2026, month: 12, day: 9)
            x.due = n != LocalDay(year: 2026, month: 12, day: 10)
            return x
        }
        XCTAssertTrue(p.allSatisfy { ![d(8), d(9), d(10)].contains($0.night) })
    }

    func testMorningReminderOnlyForASharedNightStillWaiting() {
        let tapped: (LocalDay) -> SleepReminders.Night = { n in var x = SleepReminders.Night(); x.tapped = n == LocalDay(year: 2026, month: 12, day: 8); return x }
        XCTAssertFalse(plan(now: at(8, 23, 5), night: tapped).contains { $0.kind == .morning }, "personal: no morning reminder")
        let m = plan(shared: true, now: at(8, 23, 5), night: tapped).filter { $0.kind == .morning }
        XCTAssertEqual(m.map(\.fireAt), [at(9, 7, 30)], "30 min after the 07:00 wake time")
        // Settled (the app was opened): gone.
        let settled = plan(shared: true, now: at(9, 7, 10)) { n in
            var x = SleepReminders.Night(); x.tapped = n == LocalDay(year: 2026, month: 12, day: 8); x.settled = x.tapped; return x
        }
        XCTAssertFalse(settled.contains { $0.kind == .morning })
    }
}

final class ScreenLimitWarningTests: XCTestCase {
    private let day = LocalDay(year: 2026, month: 12, day: 8)
    private func config(enabled: Bool = true, quiet: [LocalDay] = []) -> ScreenLimitWarnings.Config {
        .init(enabled: enabled, warnTitle: "w", warnBody: "w", overTitle: "o", overBody: "o", quietDays: quiet)
    }

    func testWarnAtEightyPercent() {
        XCTAssertEqual(ScreenLimitWarnings.warnMinutes(15), 12)
        XCTAssertEqual(ScreenLimitWarnings.warnMinutes(10), 8)
        XCTAssertEqual(ScreenLimitWarnings.warnMinutes(5), 4)
        XCTAssertEqual(ScreenLimitWarnings.warnMinutes(60), 48)
        XCTAssertNil(ScreenLimitWarnings.warnMinutes(1), "too short for a warning before the limit")
        for limit in ScreenLimitSettings.choices { XCTAssertNotNil(ScreenLimitWarnings.warnMinutes(limit), "every offered limit has a warning") }
    }

    func testWhenTheExtensionPosts() {
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.warn, day: day, config: config(), alreadyPosted: [], overDay: false))
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.warn, day: day, config: nil, alreadyPosted: [], overDay: false), "no config: the app never ran")
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.warn, day: day, config: config(enabled: false), alreadyPosted: [], overDay: false), "switch off")
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: day, config: config(quiet: [day]), alreadyPosted: [], overDay: false), "break day")
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.warn, day: day, config: config(), alreadyPosted: [], overDay: true), "already failed")
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.over, day: day, config: config(), alreadyPosted: [ScreenLimitWarnings.postedKey(.warn, day)], overDay: false))
        XCTAssertFalse(ScreenLimitWarnings.shouldPost(.over, day: day, config: config(), alreadyPosted: [ScreenLimitWarnings.postedKey(.over, day)], overDay: true), "once a day")
        XCTAssertTrue(ScreenLimitWarnings.shouldPost(.warn, day: day.adding(1), config: config(), alreadyPosted: [ScreenLimitWarnings.postedKey(.warn, day)], overDay: false), "a new day resets")
    }
}
