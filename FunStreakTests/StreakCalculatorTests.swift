import XCTest
@testable import FunStreak

final class StreakCalculatorTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    private var calc: StreakCalculator { StreakCalculator(calendar: cal) }

    private func date(_ d: Int, _ h: Int = 12, _ m: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 3, day: d, hour: h, minute: m))!
    }

    func testEmptyIsZero() {
        XCTAssertEqual(calc.currentStreak(checkIns: [Date](), today: date(10)), 0)
        XCTAssertEqual(calc.bestStreak(checkIns: [Date]()), 0)
    }

    func testConsecutiveDaysCount() {
        let days = [date(8), date(9), date(10)]
        XCTAssertEqual(calc.currentStreak(checkIns: days, today: date(10)), 3)
    }

    func testTodayNotCheckedYetKeepsYesterdaysStreak() {
        XCTAssertEqual(calc.currentStreak(checkIns: [date(8), date(9)], today: date(10)), 2)
    }

    func testMissedDayResets() {
        XCTAssertEqual(calc.currentStreak(checkIns: [date(7), date(8)], today: date(10)), 0)
        XCTAssertEqual(calc.currentStreak(checkIns: [date(6), date(7), date(9)], today: date(9)), 1)
    }

    func testSameDayTwiceCountsOnce() {
        XCTAssertEqual(calc.currentStreak(checkIns: [date(10, 8), date(10, 20)], today: date(10)), 1)
    }

    func testDayBoundaryIsLocalMidnight() {
        // 23:59 and 00:01 are different local days, one minute apart.
        let days = [date(9, 23, 59), date(10, 0, 1)]
        XCTAssertEqual(calc.currentStreak(checkIns: days, today: date(10, 9)), 2)
    }

    func testBestStreakSurvivesReset() {
        let days = [date(1), date(2), date(3), date(4), date(7), date(8)]
        XCTAssertEqual(calc.bestStreak(checkIns: days), 4)
        XCTAssertEqual(calc.currentStreak(checkIns: days, today: date(8)), 2)
    }

    func testStreakAcrossDaylightSavingChange() {
        // US clocks moved forward on 2026-03-08.
        let days = [date(7), date(8), date(9)]
        XCTAssertEqual(calc.currentStreak(checkIns: days, today: date(9)), 3)
    }

    func testIsCheckedIn() {
        XCTAssertTrue(calc.isCheckedIn(checkIns: [date(10, 6)], on: date(10, 22)))
        XCTAssertFalse(calc.isCheckedIn(checkIns: [date(9)], on: date(10)))
    }

    func testModelToggleAndLeaderboard() {
        let model = AppModel(repository: InMemoryRepository(), calculator: calc)
        model.addHabit(name: "Sleep", emoji: "😴")
        let habit = model.data.habits[0]
        model.addGroup(name: "Fam", habitIDs: [habit.id], demoMembers: ["Sam"])
        let group = model.data.groups[0]
        let sam = group.members[1]
        model.toggleToday(habit: habit.id, member: sam.memberID)
        XCTAssertEqual(model.leaderboard(group).first?.member.name, "Sam")
        model.toggleToday(habit: habit.id, member: sam.memberID)
        XCTAssertEqual(model.current(habit: habit.id, member: sam.memberID), 0)
    }
}
