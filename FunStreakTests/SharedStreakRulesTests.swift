import XCTest
@testable import FunStreak

/// Shared streaks M1b: member states, judging a period, finality, the ledger and the status.
/// Placeholder names (Alex, Sam, Kai). December 2026: Mon 30 Nov, Tue 1, Wed 2 ... Sun 6, Mon 7.
final class SharedStreakRulesTests: XCTestCase {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private var rules = SharedStreakRules()
    private var results: [DayResult] = []

    private func d(_ day: Int, _ month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }
    private func at(_ day: LocalDay, _ hour: Double) -> Date { day.start(in: la).addingTimeInterval(hour * 3600) }

    private func member(_ name: String, joined: LocalDay, creator: Bool = false, left: LocalDay? = nil,
                        zone: String = "America/Los_Angeles", heartbeats: Set<LocalDay>? = nil) -> SharedStreakMember {
        var m = SharedStreakMember(memberID: UUID(), userID: name, name: name, habitID: UUID(), joinDay: joined, isCreator: creator,
                                   leftDay: left, timeZoneID: zone)
        m.heartbeatDays = heartbeats ?? Set((0..<60).map { d(1, 11).adding($0) })     // active every day unless told
        return m
    }

    private func streak(_ schedule: Schedule, start: LocalDay, _ members: [SharedStreakMember]) -> SharedStreak {
        SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Gym Together", emoji: "🏋️", schedule: schedule, startDay: start,
                                                        firstWeekday: 2),
                     members: members, createdDay: start)
    }

    private func done(_ m: SharedStreakMember, _ days: LocalDay...) {
        for day in days {
            results.append(DayResult(memberID: m.memberID, habitID: m.habitID, day: day, status: .done, updatedAt: Date(),
                                     timeZoneID: m.timeZoneID))
        }
    }

    private var index: [ResultIndex.Key: DayResult] { ResultIndex.index(results) }

    private func status(_ s: SharedStreak, _ now: Date, today: LocalDay) -> SharedStreakStatus {
        rules.status(s, results: index, now: now, today: today)
    }

    private func outcome(_ s: SharedStreak, _ p: SharedStreakPeriod, _ now: Date) -> PeriodOutcome {
        rules.evaluate(s, period: p, results: index, now: now).outcome
    }

    private func week(_ start: LocalDay) -> SharedStreakPeriod { SharedStreakPeriod(start: start, end: start.adding(6)) }
    private func day(_ dd: LocalDay) -> SharedStreakPeriod { SharedStreakPeriod(start: dd, end: dd) }

    // MARK: The user's examples

    func testCreatorWithALongPersonalStreakStartsTogetherAtZero() {
        // Alex already has a long personal "Read" streak; the shared streak starts tomorrow, Sam joined today.
        let alex = member("Alex", joined: d(2), creator: true), sam = member("Sam", joined: d(2))
        let s = streak(.daily, start: d(3), [alex, sam])
        let now = status(s, at(d(2), 12), today: d(2))
        XCTAssertEqual(now.current, 0)
        XCTAssertEqual(now.state, .waiting(needed: 2), "nobody is required until tomorrow")
        // Tomorrow both check in: Together is 1 (provisional the same evening, final after 36 h).
        done(alex, d(3)); done(sam, d(3))
        XCTAssertEqual(status(s, at(d(3), 20), today: d(3)).current, 1)
        XCTAssertEqual(outcome(s, day(d(3)), at(d(3), 20)), .open, "not final before the day ends")
        XCTAssertEqual(outcome(s, day(d(3)), at(d(4), 1)), .succeeded, "both done and the day over: settled")
        XCTAssertEqual(status(s, at(d(5), 13), today: d(5)).current, 1)
    }

    func testBothCompleteADailyHabit() {
        let alex = member("Alex", joined: d(1), creator: true), sam = member("Sam", joined: d(30, 11))
        let s = streak(.daily, start: d(1), [alex, sam])
        done(alex, d(1), d(2), d(3)); done(sam, d(1), d(2), d(3))
        let st = status(s, at(d(5), 13), today: d(5))
        XCTAssertEqual(st.current, 3)
        XCTAssertEqual(st.best, 3)
    }

    func testOneMissesADailyHabit() {
        let alex = member("Alex", joined: d(1), creator: true), sam = member("Sam", joined: d(30, 11))
        let s = streak(.daily, start: d(1), [alex, sam])
        done(alex, d(1), d(2), d(3)); done(sam, d(1), d(2))          // Sam misses the 3rd
        XCTAssertEqual(outcome(s, day(d(3)), at(d(4), 6)), .open, "a miss waits for the 36 h mark")
        XCTAssertEqual(outcome(s, day(d(3)), at(d(5), 13)), .broken)
        let st = status(s, at(d(5), 13), today: d(5))
        XCTAssertEqual(st.current, 0)
        XCTAssertEqual(st.best, 2, "the best run is kept")
    }

    func testWeeklyThreeOfThreeMet() {
        let alex = member("Alex", joined: d(30, 11), creator: true), sam = member("Sam", joined: d(25, 11))
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [alex, sam])
        done(alex, d(30, 11), d(2), d(4)); done(sam, d(1), d(3), d(5))
        XCTAssertEqual(outcome(s, week(d(30, 11)), at(d(8), 13)), .succeeded)
        XCTAssertEqual(status(s, at(d(8), 13), today: d(8)).current, 1)
    }

    func testWeeklyTargetNotMet() {
        let alex = member("Alex", joined: d(30, 11), creator: true), sam = member("Sam", joined: d(25, 11))
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [alex, sam])
        done(alex, d(30, 11), d(2), d(4)); done(sam, d(1), d(3))
        let e = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(8), 13))
        XCTAssertEqual(e.outcome, .broken)
        XCTAssertEqual(e.progress.map(\.done), [3, 2])
        XCTAssertEqual(e.progress.map(\.target), [3, 3])
    }

    func testAMemberJoinsMidWeek() {
        let alex = member("Alex", joined: d(30, 11), creator: true)
        let sam = member("Sam", joined: d(2))                                     // Wednesday
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [alex, sam])
        done(alex, d(30, 11), d(1))
        let thisWeek = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(2), 12))
        XCTAssertEqual(thisWeek.progress.map(\.state), [.active, .active], "Sam counts from the day they join, in this week too")
        XCTAssertEqual(thisWeek.progress.first?.done, 2, "Alex's 2/3 still shows")
        XCTAssertEqual(thisWeek.outcome, .open, "the week is not over")
        // Next week both take part.
        done(alex, d(7), d(9), d(11)); done(sam, d(8), d(10), d(12))
        let next = rules.evaluate(s, period: week(d(7)), results: index, now: at(d(15), 13))
        XCTAssertEqual(next.progress.map(\.state), [.active, .active])
        XCTAssertEqual(next.outcome, .succeeded)
        XCTAssertEqual(status(s, at(d(15), 13), today: d(15)).current, 1, "week 1 is final (Sam missed it) and breaks; week 2 starts the run")
    }

    func testAMemberJoinsAfterCreation() {
        let alex = member("Alex", joined: d(1), creator: true)
        let sam = member("Sam", joined: d(3))
        let s = streak(.daily, start: d(1), [alex, sam])
        done(alex, d(1), d(2), d(3), d(4)); done(sam, d(3), d(4))
        // Days 1-2: only Alex takes part (waiting). Sam joins on the 3rd and counts from that same day: days 3 and 4 are together.
        XCTAssertEqual(outcome(s, day(d(2)), at(d(6), 0)), .waiting)
        XCTAssertEqual(outcome(s, day(d(3)), at(d(6), 0)), .succeeded)
        XCTAssertEqual(status(s, at(d(6), 13), today: d(6)).current, 2)
    }

    // MARK: Waiting, excused, paused

    func testAloneOrInvitedIsWaiting() {
        let alex = member("Alex", joined: d(1), creator: true)
        let s = streak(.daily, start: d(1), [alex])
        done(alex, d(1), d(2))
        let st = status(s, at(d(5), 13), today: d(5))
        XCTAssertEqual(st.state, .waiting(needed: 1))
        XCTAssertEqual(st.current, 0)
    }

    func testAnExcusedMemberIsNotRequired() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(25, 11)), c = member("Kai", joined: d(25, 11))
        rules.onBreak = { m, _, _ in m == c.memberID }
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, b, c])
        done(a, d(30, 11), d(2), d(4)); done(b, d(1), d(3), d(5))
        let e = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(8), 13))
        XCTAssertEqual(e.progress.map(\.state), [.active, .active, .excused])
        XCTAssertEqual(e.outcome, .succeeded)
    }

    func testABreakDoesNotHideAMiss() {
        // Q1: Kai on a break and Sam misses: the period is broken.
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(25, 11)), c = member("Kai", joined: d(25, 11))
        rules.onBreak = { m, _, _ in m == c.memberID }
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, b, c])
        done(a, d(30, 11), d(2), d(4)); done(b, d(1))
        XCTAssertEqual(outcome(s, week(d(30, 11)), at(d(8), 13)), .broken)
    }

    func testFewerThanTwoCountedIsPaused() {
        // Two people, one on a break: one person cannot carry "together" (§15 #8).
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(25, 11))
        rules.onBreak = { m, _, _ in m == b.memberID }
        let s = streak(.daily, start: d(1), [a, b])
        done(a, d(1), d(2))
        XCTAssertEqual(outcome(s, day(d(1)), at(d(4), 13)), .paused)
        let st = status(s, at(d(4), 13), today: d(4))
        XCTAssertEqual(st.current, 0, "paused neither adds nor breaks")
    }

    func testASaveOnlyExcusesInASharedStreak() {
        // A save keeps the PERSONAL streak; in a shared streak it only excuses the person (§15 #9).
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(25, 11)), c = member("Kai", joined: d(25, 11))
        rules.saved = { m, _, day in m == b.memberID && day == self.d(2) }
        let s = streak(.daily, start: d(1), [a, b, c])
        done(a, d(1), d(2)); done(b, d(1)); done(c, d(1), d(2))
        let e = rules.evaluate(s, period: day(d(2)), results: index, now: at(d(4), 13))
        XCTAssertEqual(e.progress.map(\.state), [.active, .excused, .active])
        XCTAssertEqual(e.outcome, .succeeded)
        XCTAssertEqual(status(s, at(d(4), 13), today: d(4)).current, 2)
    }

    func testAnExcusedDayLowersAWeeklyTargetButNotBelowOne() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(25, 11))
        rules.onBreak = { m, _, day in m == b.memberID && day == self.d(1) }
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, b])
        done(a, d(30, 11), d(2), d(4)); done(b, d(3), d(5))
        let e = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(8), 13))
        XCTAssertEqual(e.progress.map(\.target), [3, 2])
        XCTAssertEqual(e.outcome, .succeeded)
        var one = rules
        one.onBreak = { m, _, day in m == b.memberID && day != self.d(6) }           // 6 of 7 days excused
        XCTAssertEqual(one.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(8), 13)).progress[1].target, 1)
    }

    // MARK: Quiet members

    func testThreeQuietDaysMakeADailyMemberInactive() {
        let a = member("Alex", joined: d(1, 11), creator: true)
        let b = member("Sam", joined: d(1, 11), heartbeats: Set((1...20).map { d($0, 11) }))   // nothing after 20 Nov
        let c = member("Kai", joined: d(1, 11))
        let s = streak(.daily, start: d(1, 11), [a, b, c])
        let e = rules.evaluate(s, period: day(d(1)), results: index, now: at(d(1), 12))
        XCTAssertEqual(e.progress.map(\.state), [.active, .inactive, .active])
    }

    func testAQuietStretchInsideAWeekStillCounts() {
        // Sam is quiet Monday to Wednesday, then trains: not inactive for the week (§15 #7).
        let a = member("Alex", joined: d(1, 11), creator: true)
        let b = member("Sam", joined: d(1, 11), heartbeats: Set((1...29).map { d($0, 11) } + [d(3), d(4), d(5)]))
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, b])
        done(a, d(30, 11), d(2), d(4)); done(b, d(3), d(4), d(5))
        let e = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(8), 13))
        XCTAssertEqual(e.progress.map(\.state), [.active, .active])
        XCTAssertEqual(e.outcome, .succeeded)
    }

    func testAWholeQuietWeekIsInactive() {
        let a = member("Alex", joined: d(1, 11), creator: true)
        let b = member("Sam", joined: d(1, 11), heartbeats: Set((1...29).map { d($0, 11) }))
        let c = member("Kai", joined: d(1, 11))
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, b, c])
        done(a, d(30, 11), d(2), d(4)); done(c, d(1), d(3), d(5))
        XCTAssertEqual(rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(3), 12)).progress[1].state, .active,
                       "not judged quiet while the week is running")
        let e = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(8), 13))
        XCTAssertEqual(e.progress[1].state, .inactive)
        XCTAssertEqual(e.outcome, .succeeded)
    }

    // MARK: Finality

    func testAWeekIsNotFinalEarlyAndAnUndoIsHonored() {
        let a = member("Alex", joined: d(30, 11), creator: true), b = member("Sam", joined: d(25, 11))
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, b])
        done(a, d(30, 11), d(1), d(2)); done(b, d(30, 11), d(1), d(2))
        let midWeek = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(3), 9))
        XCTAssertEqual(midWeek.outcome, .open, "3/3 on Wednesday is not final")
        XCTAssertTrue(midWeek.allMet)
        XCTAssertEqual(status(s, at(d(3), 9), today: d(3)).current, 1, "a provisional +1")
        // Sam undoes Wednesday's check-in: the week is open again and not met.
        results.removeAll { $0.memberID == b.memberID && $0.day == d(2) }
        let after = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(3), 10))
        XCTAssertEqual(after.outcome, .open)
        XCTAssertFalse(after.allMet)
        XCTAssertEqual(status(s, at(d(3), 10), today: d(3)).current, 0)
    }

    func testADayIsFinalAfterThirtySixHours() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        let s = streak(.daily, start: d(1), [a, b])
        done(a, d(1))
        XCTAssertEqual(outcome(s, day(d(1)), at(d(2), 24 + 11.5)), .open)
        XCTAssertEqual(outcome(s, day(d(1)), at(d(2), 24 + 12.5)), .broken)
    }

    func testTimeZonesSpreadIsClampedToFourteenHours() {
        // Auckland is 21 h ahead of Los Angeles in December. The latest deadline would be LA's; it is clamped to
        // Auckland's + 14 h.
        let a = member("Alex", joined: d(1), creator: true, zone: "Pacific/Auckland"), b = member("Sam", joined: d(30, 11))
        let s = streak(.daily, start: d(1), [a, b])
        done(a, d(1))
        let nz = TimeZone(identifier: "Pacific/Auckland")!
        let aucklandDeadline = d(1).end(in: nz).addingTimeInterval(36 * 3600)
        XCTAssertEqual(rules.evaluate(s, period: day(d(1)), results: index, now: aucklandDeadline.addingTimeInterval(13 * 3600)).outcome, .open)
        XCTAssertEqual(rules.evaluate(s, period: day(d(1)), results: index, now: aucklandDeadline.addingTimeInterval(14.5 * 3600)).outcome, .broken)
    }

    // MARK: Leaving and rejoining

    func testALeaveKeepsTheStreakWithTheOthersThenWaits() {
        let a = member("Alex", joined: d(30, 11), creator: true), b = member("Sam", joined: d(25, 11))
        var c = member("Kai", joined: d(25, 11))
        c.leftDay = d(9)                                             // leaves in week 2
        var s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, b, c])
        done(a, d(30, 11), d(2), d(4), d(7), d(9), d(11)); done(b, d(1), d(3), d(5), d(8), d(10), d(12)); done(c, d(1), d(2), d(3))
        let w2 = rules.evaluate(s, period: week(d(7)), results: index, now: at(d(15), 13))
        XCTAssertEqual(w2.outcome, .succeeded, "the two who stay carry on")
        XCTAssertFalse(w2.progress.contains { $0.memberID == c.memberID }, "the leaver is not shown for that week")
        XCTAssertEqual(rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(15), 13)).outcome, .succeeded,
                       "week 1 is unchanged")
        XCTAssertEqual(status(s, at(d(15), 13), today: d(15)).current, 2)
        // Sam leaves too: one person left, the streak waits and keeps its number.
        s.members[1].leftDay = d(14)
        let st = status(s, at(d(16), 13), today: d(16))
        XCTAssertEqual(st.state, .waiting(needed: 1))
        XCTAssertEqual(st.current, 2)
    }

    func testARejoinIsANewMembershipFromItsJoinDay() {
        let a = member("Alex", joined: d(30, 11), creator: true)
        var first = member("Sam", joined: d(25, 11)); first.leftDay = d(1)
        var again = member("Sam", joined: d(3)); again.userID = first.userID
        let s = streak(.timesPerPeriod(.week, 3), start: d(30, 11), [a, first, again])
        let w1 = rules.evaluate(s, period: week(d(30, 11)), results: index, now: at(d(4), 12))
        XCTAssertEqual(w1.progress.map(\.state), [.active, .active], "the old row is gone, the new one counts from its join day")
        let w2 = rules.evaluate(s, period: week(d(7)), results: index, now: at(d(8), 12))
        XCTAssertEqual(w2.progress.map(\.state), [.active, .active])
    }

    // MARK: Ledger and fold

    func testFoldKeepsTheBestAndPausesChangeNothing() {
        let runs = [SharedPeriodRun(first: d(1), last: d(5), count: 5, outcome: .succeeded),
                    SharedPeriodRun(first: d(6), last: d(6), count: 1, outcome: .paused),
                    SharedPeriodRun(first: d(7), last: d(8), count: 2, outcome: .succeeded),
                    SharedPeriodRun(first: d(9), last: d(9), count: 1, outcome: .broken),
                    SharedPeriodRun(first: d(10), last: d(11), count: 2, outcome: .succeeded)]
        let f = SharedStreakRules.fold(runs)
        XCTAssertEqual(f.current, 2)
        XCTAssertEqual(f.best, 7, "a pause does not break a run")
        XCTAssertNil(f.lostByLastBreak)
        XCTAssertEqual(SharedStreakRules.fold(Array(runs.prefix(4))).lostByLastBreak, 7)
    }

    func testThreeYearsOfDailySuccessIsOneRun() {
        var runs: [SharedPeriodRun] = []
        for i in 0..<(3 * 365) { SharedStreakRules.append(&runs, period: d(1, 1).adding(i), .succeeded) }
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs[0].count, 1095)
    }

    func testTheLedgerStopsAtTheFirstUnfinishedPeriod() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        let s = streak(.daily, start: d(1), [a, b])
        done(a, d(1), d(2), d(3)); done(b, d(1), d(2), d(3))
        let runs = rules.extendLedger(s, results: index, now: at(d(4), 9), today: d(4))
        XCTAssertEqual(runs, [SharedPeriodRun(first: d(1), last: d(3), count: 3, outcome: .succeeded)],
                       "day 4 is still open and is not written")
    }

    func testABreakShowsUntilTheNewPeriodStarts() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        let s = streak(.daily, start: d(1), [a, b])
        done(a, d(1), d(2), d(3)); done(b, d(1), d(2))
        XCTAssertEqual(status(s, at(d(5), 13), today: d(5)).state, .broken(lost: 2))
        done(a, d(5))
        XCTAssertEqual(status(s, at(d(5), 14), today: d(5)).state, .active, "cleared once the new period has a check-in")
    }

    func testAnEndedStreakIsReadOnly() {
        let a = member("Alex", joined: d(1), creator: true), b = member("Sam", joined: d(30, 11))
        var s = streak(.daily, start: d(1), [a, b])
        done(a, d(1), d(2), d(3), d(4)); done(b, d(1), d(2), d(3), d(4))
        s.endedDay = d(2)
        let st = status(s, at(d(6), 13), today: d(6))
        XCTAssertEqual(st.state, .ended)
        XCTAssertEqual(rules.extendLedger(s, results: index, now: at(d(6), 13), today: d(6)).first?.count, 2, "nothing after the end")
    }
}
