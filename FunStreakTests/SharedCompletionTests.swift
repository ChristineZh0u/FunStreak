import XCTest
@testable import FunStreak

/// Shared streaks M2c: the "Week 9 Together" moment fires only on my check-in that completes the period.
final class SharedCompletionTests: XCTestCase {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private func d(_ day: Int, _ month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }
    private func at(_ day: LocalDay, _ hour: Double) -> Date { day.start(in: la).addingTimeInterval(hour * 3600) }
    private var results: [DayResult] = []
    private let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Alex", habitID: UUID(), joinDay: LocalDay(year: 2026, month: 11, day: 1),
                                        isCreator: true, timeZoneID: "America/Los_Angeles",
                                        heartbeatDays: Set((0..<60).map { LocalDay(year: 2026, month: 11, day: 1).adding($0) }))
    private let sam = SharedStreakMember(memberID: UUID(), userID: "sam", name: "Sam", habitID: UUID(), joinDay: LocalDay(year: 2026, month: 11, day: 1),
                                         timeZoneID: "America/Los_Angeles",
                                         heartbeatDays: Set((0..<60).map { LocalDay(year: 2026, month: 11, day: 1).adding($0) }))
    private func done(_ m: SharedStreakMember, _ days: [LocalDay]) {
        results += days.map { DayResult(memberID: m.memberID, habitID: m.habitID, day: $0, status: .done, updatedAt: Date(), timeZoneID: la.identifier) }
    }
    private func weekly() -> SharedStreak {
        SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Gym Together", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3),
                                                        startDay: d(2, 11), firstWeekday: 2),
                     members: [me, sam], createdDay: d(2, 11))
    }
    private func status(_ s: SharedStreak, _ now: Date, _ today: LocalDay) -> SharedStreakStatus {
        SharedStreakRules().status(s, results: ResultIndex.index(results), now: now, today: today)
    }

    func testMyCheckInThatCompletesTheWeekFires() {
        let s = weekly()
        // Four earlier weeks done together.
        for w in 0..<4 { let start = d(2, 11).adding(7 * w); done(me, [start, start.adding(1), start.adding(2)]); done(sam, [start, start.adding(1), start.adding(2)]) }
        done(sam, [d(30, 11), d(1), d(2)]); done(me, [d(30, 11), d(1)])
        let before = status(s, at(d(3), 9), d(3))
        done(me, [d(3)])
        let after = status(s, at(d(3), 9), d(3))
        let c = SharedCompletion.detect(streak: s, before: before, after: after, me: AppData.meID)
        XCTAssertEqual(c?.myBefore, 2)
        XCTAssertEqual(c?.myAfter, 3)
        XCTAssertEqual(c?.target, 3)
        XCTAssertEqual(c?.count, 5, "Week 5 Together")
        XCTAssertEqual(c?.unit, .week)
        XCTAssertEqual(c?.newBest, true)
    }

    func testANonCompletingCheckInOrAFriendsCompletionDoesNotFire() {
        let s = weekly()
        done(me, [d(30, 11)])
        let before = status(s, at(d(1), 9), d(1))
        done(me, [d(1)])                                   // 2/3: not met yet
        XCTAssertNil(SharedCompletion.detect(streak: s, before: before, after: status(s, at(d(1), 9), d(1)), me: AppData.meID))
        // I already have 3/3; Sam's last check-in completes it: not my moment.
        done(me, [d(2)]); done(sam, [d(30, 11), d(1)])
        let b2 = status(s, at(d(3), 9), d(3))
        done(sam, [d(3)])
        XCTAssertNil(SharedCompletion.detect(streak: s, before: b2, after: status(s, at(d(3), 9), d(3)), me: AppData.meID))
    }

    func testNoMomentWhileWaitingAlone() {
        var s = weekly()
        s.members = [me]
        done(me, [d(30, 11), d(1)])
        let before = status(s, at(d(2), 9), d(2))
        done(me, [d(2)])
        XCTAssertNil(SharedCompletion.detect(streak: s, before: before, after: status(s, at(d(2), 9), d(2)), me: AppData.meID))
    }

    func testNotANewBestWhenARunWasLongerBefore() {
        let s = weekly()
        // Weeks 1-3 together, week 4 missed, week 5 now.
        for w in 0..<3 { let start = d(2, 11).adding(7 * w); done(me, [start, start.adding(1), start.adding(2)]); done(sam, [start, start.adding(1), start.adding(2)]) }
        done(sam, [d(30, 11), d(1), d(2)]); done(me, [d(30, 11), d(1)])
        let before = status(s, at(d(3), 9), d(3))
        done(me, [d(3)])
        let c = SharedCompletion.detect(streak: s, before: before, after: status(s, at(d(3), 9), d(3)), me: AppData.meID)
        XCTAssertEqual(c?.count, 1)
        XCTAssertEqual(c?.newBest, false)
    }
}
