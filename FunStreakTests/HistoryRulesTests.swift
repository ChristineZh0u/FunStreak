import XCTest
@testable import FunStreak

/// The read-only month view: what each day shows, and the grid layout.
final class HistoryRulesTests: XCTestCase {
    private func d(_ day: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: day) }

    func testEachDayShowsWhatWasStored() {
        let today = d(10)
        func mark(_ day: Int, _ schedule: Schedule = .daily) -> DayMark {
            HistoryRules.mark(day: d(day), today: today, firstDay: d(2), done: [d(3), d(10)], saved: [d(4)],
                              excused: [d(5)], schedule: schedule)
        }
        XCTAssertEqual(mark(1), .none, "before the habit started")
        XCTAssertEqual(mark(3), .done)
        XCTAssertEqual(mark(4), .saved)
        XCTAssertEqual(mark(5), .excused)
        XCTAssertEqual(mark(6), .missed)
        XCTAssertEqual(mark(10), .done)
        XCTAssertEqual(mark(11), .none, "the future")
        XCTAssertEqual(mark(6, .timesPerPeriod(.week, 3)), .open, "a times-per-week day is never missed on its own")
        // 2026-12-06 is a Sunday; a weekdays-only habit owes nothing then.
        XCTAssertEqual(mark(6, .weekdays([2, 3, 4, 5, 6])), .notDue)
        XCTAssertEqual(HistoryRules.mark(day: today, today: today, firstDay: d(2), done: [], saved: [], excused: [], schedule: .daily),
                       .open, "today is not missed yet")
    }

    func testTheGridStartsUnderTheRightWeekday() {
        // December 2026 starts on a Tuesday (weekday 3).
        let sunday = HistoryRules.grid(year: 2026, month: 12, firstWeekday: 1)
        XCTAssertEqual(sunday.prefix(2).compactMap { $0 }.count, 0)
        XCTAssertEqual(sunday[2], d(1))
        XCTAssertEqual(sunday.compactMap { $0 }.count, 31)
        let monday = HistoryRules.grid(year: 2026, month: 12, firstWeekday: 2)
        XCTAssertEqual(monday[1], d(1))
    }
}
