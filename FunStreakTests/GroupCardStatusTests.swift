import XCTest
@testable import FunStreak

/// Today > Groups card: the one status line, from the strict-majority tally.
final class GroupCardStatusTests: XCTestCase {
    private let deadline = Date(timeIntervalSince1970: 1_800_000_000)
    private func tally(_ done: Int, _ of: Int, _ needed: Int) -> TodayViewModel.SharedCard.Tally { .init(done: done, of: of, needed: needed) }

    func testSafeWhenEnoughMet() {
        let s = GroupStatus.make(state: .active, tally: tally(3, 4, 3), now: deadline.addingTimeInterval(-60), deadline: deadline)
        XCTAssertEqual(s, GroupStatus(done: 3, of: 4, more: nil, tone: .safe), "safe even in the last hours")
    }

    func testNeedsMoreThenAtRiskInTheNearWindow() {
        let early = GroupStatus.make(state: .active, tally: tally(1, 4, 3), now: deadline.addingTimeInterval(-StreakMark.nearWindow - 60), deadline: deadline)
        XCTAssertEqual(early, GroupStatus(done: 1, of: 4, more: 2, tone: .needsMore))
        let late = GroupStatus.make(state: .active, tally: tally(1, 4, 3), now: deadline.addingTimeInterval(-60), deadline: deadline)
        XCTAssertEqual(late.tone, .atRisk)
        XCTAssertEqual(late.more, 2)
    }

    func testSleepGroupsAreNeverRedFromTheClock() {
        let s = GroupStatus.make(state: .active, tally: tally(0, 2, 2), now: deadline.addingTimeInterval(-60), deadline: nil)
        XCTAssertEqual(s.tone, .needsMore)
    }

    func testPausedWaitingEndedAndUnsupportedAreNeutral() {
        for state: SharedStreakState in [.paused, .waiting(needed: 1), .ended, .unsupported] {
            XCTAssertEqual(GroupStatus.make(state: state, tally: nil, now: deadline, deadline: deadline).tone, .neutral)
        }
        XCTAssertEqual(GroupStatus.make(state: .active, tally: nil, now: deadline, deadline: deadline).tone, .neutral, "fewer than 2 counted")
    }

    func testABrokenRunStillShowsWhatTodayNeeds() {
        XCTAssertEqual(GroupStatus.make(state: .broken(lost: 4), tally: tally(1, 3, 2), now: deadline.addingTimeInterval(-9 * 3600), deadline: deadline).more, 1)
    }

    func testSubtitle() {
        XCTAssertEqual(TodayViewModel.groupsSubtitle(count: 1, anyWeekly: false), tr("1 group") + " · " + tr("Daily streaks together"))
        XCTAssertEqual(TodayViewModel.groupsSubtitle(count: 3, anyWeekly: true), tr("\(3) groups") + " · " + tr("Streaks together"))
    }
}
