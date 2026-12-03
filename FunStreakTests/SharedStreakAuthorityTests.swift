import XCTest
@testable import FunStreak

/// Shared streaks M1c: the rule seam, the owner's record as the authority, late saves, and the promise that personal
/// streaks and bests never change. Placeholder names only.
final class SharedStreakAuthorityTests: XCTestCase {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private var results: [DayResult] = []
    private func d(_ day: Int, _ month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }
    private func at(_ day: LocalDay, _ hour: Double) -> Date { day.start(in: la).addingTimeInterval(hour * 3600) }
    private func member(_ name: String, joined: LocalDay, creator: Bool = false, habit: UUID = UUID()) -> SharedStreakMember {
        var m = SharedStreakMember(memberID: UUID(), userID: name, name: name, habitID: habit, joinDay: joined, isCreator: creator,
                                   timeZoneID: la.identifier)
        m.heartbeatDays = Set((0..<60).map { d(1, 11).adding($0) })
        return m
    }
    private func done(_ m: SharedStreakMember, _ days: [LocalDay]) {
        results += days.map { DayResult(memberID: m.memberID, habitID: m.habitID, day: $0, status: .done, updatedAt: Date(), timeZoneID: la.identifier) }
    }
    private var index: [ResultIndex.Key: DayResult] { ResultIndex.index(results) }
    private func daily(_ members: [SharedStreakMember]) -> SharedStreak {
        SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily, startDay: d(1), firstWeekday: 2),
                     members: members, createdDay: d(1))
    }

    func testTheRuleSeam() {
        let met = SharedStreakProgress(memberID: UUID(), userID: nil, name: "Alex", done: 1, target: 1, state: .active, met: true, settled: true)
        var missed = met; missed.met = false
        XCTAssertTrue(SharedStreakRules.isMet(rule: .allActive, counted: [met, met]))
        XCTAssertFalse(SharedStreakRules.isMet(rule: .allActive, counted: [met, missed]))
        XCTAssertNil(SharedStreakRule.decode("groupTotal"), "a future rule is not read as a known one")
    }

    func testAnUnsupportedStreakIsNeverASuccess() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        var s = daily([a, b])
        done(a, [d(1), d(2)]); done(b, [d(1), d(2)])
        s.unsupported = true
        let st = SharedStreakRules().status(s, results: index, now: at(d(4), 13), today: d(4))
        XCTAssertEqual(st.state, .unsupported)
    }

    func testTheOwnersRecordOverridesTheLocalCache() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        var s = daily([a, b])
        done(a, [d(1), d(2), d(3), d(4)]); done(b, [d(1), d(2), d(3), d(4)])
        let rules = SharedStreakRules()
        s.ledger = rules.extendLedger(s, results: index, now: at(d(6), 13), today: d(6))
        XCTAssertEqual(SharedStreakRules.fold(s.ledger).current, 4)
        // The owner judged day 2 as broken (a result this phone never saw): the owner wins for days 1-2.
        s.ownerLedger = [SharedPeriodRun(first: d(1), last: d(1), count: 1, outcome: .succeeded),
                         SharedPeriodRun(first: d(2), last: d(2), count: 1, outcome: .broken)]
        let merged = rules.effectiveLedger(s)
        XCTAssertEqual(merged.map(\.outcome), [.succeeded, .broken, .succeeded])
        XCTAssertEqual(merged.last?.count, 2, "days 3-4 from the local cache")
        XCTAssertEqual(rules.status(s, results: index, now: at(d(6), 13), today: d(6)).current, 2)
    }

    func testALateSaveBeforeFinalExcusesButAfterFinalChangesNothing() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11)), c = member("Kai", joined: d(30, 11))
        var s = daily([a, b, c])
        done(a, [d(1), d(2)]); done(b, [d(1)]); done(c, [d(1), d(2)])     // Sam misses day 2
        var rules = SharedStreakRules()
        // Before day 2 is final (36 h), Sam uses a save: Sam is excused and day 2 succeeds.
        rules.saved = { m, _, day in m == b.memberID && day == self.d(2) }
        XCTAssertEqual(rules.evaluate(s, period: SharedStreakPeriod(start: d(2), end: d(2)), results: index, now: at(d(3), 20)).outcome,
                       .succeeded)
        // Without the save, day 2 becomes final and broken, and is written to the ledger.
        let plain = SharedStreakRules()
        s.ledger = plain.extendLedger(s, results: index, now: at(d(4), 13), today: d(4))
        XCTAssertEqual(s.ledger.last?.outcome, .broken)
        // A save applied after that changes nothing: the finished period is not judged again.
        XCTAssertEqual(rules.extendLedger(s, results: index, now: at(d(4), 13), today: d(4)), s.ledger)
    }

    func testALeaveTheOtherPhoneLearnsLateIsResolvedByTheOwner() {
        // Phone B judged day 3 before it learned Kai left on day 3: it saw a miss and wrote "broken".
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        let c = member("Kai", joined: d(30, 11))
        var s = daily([a, b, c])
        done(a, [d(1), d(2), d(3)]); done(b, [d(1), d(2), d(3)]); done(c, [d(1), d(2)])
        s.ledger = SharedStreakRules().extendLedger(s, results: index, now: at(d(5), 13), today: d(4))
        XCTAssertEqual(s.ledger.last?.outcome, .broken)
        // The owner knew about the leave: day 3 succeeded. Its record replaces phone B's.
        s.members[2].leftDay = d(3)
        s.ownerLedger = [SharedPeriodRun(first: d(1), last: d(3), count: 3, outcome: .succeeded)]
        XCTAssertEqual(SharedStreakRules().status(s, results: index, now: at(d(5), 13), today: d(4)).current, 3)
    }

    /// T-PERSONAL: a personal streak and personal best come only from the person's own check-ins. Creating, joining,
    /// leaving, rejoining, a break, a save, an owner hand-off record or any shared judging never changes them.
    func testPersonalStreakAndBestNeverChange() {
        let readHabit = UUID()
        let alex = member("Alex", joined: d(1), creator: true, habit: readHabit)
        // Alex: a 37-day personal streak before the shared streak, and an older best of 40.
        let personalDays = (0..<37).map { d(1).adding(-37 + $0) } + (0..<40).map { d(1, 9).adding($0) }
        done(alex, personalDays)
        let before = results
        func personal() -> (Int, Int) {
            let days = Set(results.filter { $0.memberID == alex.memberID && $0.habitID == readHabit && $0.isSuccess }.map(\.day))
            return (DayStreak.current(days, today: d(1)), DayStreak.best(days))
        }
        let start = personal()
        XCTAssertEqual(start.0, 37)
        XCTAssertEqual(start.1, 40)

        var s = daily([alex])
        var rules = SharedStreakRules()
        rules.onBreak = { _, _, _ in true }
        rules.saved = { _, _, _ in true }
        let sam = member("Sam", joined: d(1))
        s.members.append(sam)                                        // someone joins
        _ = rules.status(s, results: index, now: at(d(3), 12), today: d(3))
        s.members[1].leftDay = d(2)                                  // and leaves
        s.members.append(member("Sam", joined: d(4)))                // and rejoins
        s.ledger = rules.extendLedger(s, results: index, now: at(d(9), 12), today: d(8))
        s.ownerLedger = [SharedPeriodRun(first: d(1), last: d(1), count: 1, outcome: .broken)]
        _ = SharedStreakRules().status(s, results: index, now: at(d(9), 12), today: d(8))

        XCTAssertEqual(results, before, "shared code never writes a check-in")
        XCTAssertEqual(personal().0, start.0)
        XCTAssertEqual(personal().1, start.1)
    }
}
