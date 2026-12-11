import XCTest
@testable import FunStreak

/// Revision 3 (docs/GROUPS_VS_PERSONAL_DESIGN.md R4/R8 final): strict majority, the frozen set, own targets, the rule per
/// period, migration and the hand-off guard. Placeholder names. December 2026: Mon 7, Tue 8 ... Sun 13, Mon 14.
final class MajorityRuleTests: XCTestCase {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private var rules = SharedStreakRules()
    private var results: [DayResult] = []

    private func d(_ day: Int, _ month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }
    private func at(_ day: LocalDay, _ hour: Double) -> Date { day.start(in: la).addingTimeInterval(hour * 3600) }

    private func member(_ name: String, joined: LocalDay = LocalDay(year: 2026, month: 11, day: 1), creator: Bool = false,
                        left: LocalDay? = nil, targets: [SharedStreakGoal.TargetChange]? = nil, quiet: Bool = false) -> SharedStreakMember {
        var m = SharedStreakMember(memberID: UUID(), userID: name, name: name, habitID: UUID(), joinDay: joined, isCreator: creator,
                                   leftDay: left, timeZoneID: la.identifier, targets: targets)
        m.heartbeatDays = quiet ? [] : Set((0..<60).map { d(1, 11).adding($0) })
        return m
    }

    private func makeGroup(_ members: [SharedStreakMember]) -> SharedStreak { makeGroup(.daily, members) }
    private func makeGroup(rule: SharedStreakRule, _ members: [SharedStreakMember]) -> SharedStreak { makeGroup(.daily, rule: rule, members) }

    private func makeGroup(_ schedule: Schedule, rule: SharedStreakRule = .majority, start: LocalDay = LocalDay(year: 2026, month: 11, day: 2),
                       _ members: [SharedStreakMember]) -> SharedStreak {
        SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Sleep Early", emoji: "🌙", schedule: schedule, rule: rule, startDay: start,
                                                        firstWeekday: 2),
                     members: members, createdDay: start)
    }

    private func done(_ m: SharedStreakMember, _ days: LocalDay...) {
        for day in days {
            results.append(DayResult(memberID: m.memberID, habitID: m.habitID, day: day, status: .done, updatedAt: Date(), timeZoneID: m.timeZoneID))
        }
    }

    private var index: [ResultIndex.Key: DayResult] { ResultIndex.index(results) }
    private func day(_ x: LocalDay) -> SharedStreakPeriod { SharedStreakPeriod(start: x, end: x) }
    private func week(_ x: LocalDay) -> SharedStreakPeriod { SharedStreakPeriod(start: x, end: x.adding(6)) }
    private func eval(_ s: SharedStreak, _ p: SharedStreakPeriod, _ now: Date) -> PeriodEvaluation { rules.evaluate(s, period: p, results: index, now: now) }
    private func final(_ p: SharedStreakPeriod) -> Date { at(p.end, 24 + 37) }

    // MARK: minimumRequired

    func testMinimumRequiredIsStrictMajority() {
        XCTAssertEqual((2...6).map(SharedStreakRule.minimumRequired), [2, 2, 3, 3, 4])
        XCTAssertEqual(SharedStreakRule.minimumRequired(1), 1, "a set of 1 is paused before this is asked")
    }

    func testSleepEarlyThreeOfFourPassesTwoOfFourBreaks() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia"), e = member("Lena")
        let s = makeGroup([a, b, c, e])
        done(a, d(8)); done(b, d(8)); done(c, d(8))
        XCTAssertEqual(eval(s, day(d(8)), final(day(d(8)))).outcome, .succeeded)
        done(a, d(9)); done(b, d(9))
        XCTAssertEqual(eval(s, day(d(9)), final(day(d(9)))).outcome, .broken)
        let t = SharedStreakRules.tally(eval(s, day(d(9)), final(day(d(9)))), rule: .majority)
        XCTAssertEqual(t.done, 2); XCTAssertEqual(t.of, 4); XCTAssertEqual(t.needed, 3)
    }

    func testPairNeedsBoth() {
        let a = member("Sam", creator: true), b = member("Kai")
        let s = makeGroup([a, b])
        done(a, d(8))
        XCTAssertEqual(eval(s, day(d(8)), final(day(d(8)))).outcome, .broken)
    }

    func testOneOrNobodyIsPaused() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia")
        let s = makeGroup([a, b, c])
        rules.onBreak = { m, _, _ in m != a.memberID }         // the other two are on a break all day
        done(a, d(8))
        XCTAssertEqual(eval(s, day(d(8)), final(day(d(8)))).outcome, .paused)
        rules.onBreak = { _, _, _ in true }
        XCTAssertEqual(eval(s, day(d(8)), final(day(d(8)))).outcome, .paused)
    }

    // MARK: The frozen set

    func testQuietMemberCountsAsAMiss() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia", quiet: true)
        let s = makeGroup([a, b, c])
        done(a, d(8))
        let e = eval(s, day(d(8)), final(day(d(8))))
        XCTAssertEqual(e.progress.first { $0.name == "Mia" }?.state, .active)
        XCTAssertEqual(e.outcome, .broken, "1 of 3 met, needs 2")
        // The old rule left a quiet member out.
        let old = makeGroup(rule: .allActive, [a, b, c])
        XCTAssertEqual(eval(old, day(d(8)), final(day(d(8)))).progress.first { $0.name == "Mia" }?.state, .inactive)
    }

    func testJoinerCountsFromTheNextWholePeriod() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia", joined: d(9))
        let s = makeGroup([a, b, c])
        XCTAssertEqual(eval(s, day(d(9)), at(d(9), 12)).progress.first { $0.name == "Mia" }?.state, .joining, "joins today: from tomorrow")
        XCTAssertEqual(eval(s, day(d(10)), at(d(10), 12)).progress.first { $0.name == "Mia" }?.state, .active)
        // Weekly: joins Wednesday, counts from next Monday.
        let w = makeGroup(.timesPerPeriod(.week, 2), [a, b, member("Lena", joined: d(9))])
        XCTAssertEqual(eval(w, week(d(7)), at(d(9), 12)).progress.first { $0.name == "Lena" }?.state, .joining)
        XCTAssertEqual(eval(w, week(d(14)), at(d(14), 12)).progress.first { $0.name == "Lena" }?.state, .active)
    }

    func testJoinerOnlyWithTheCreatorIsPausedNotWaiting() {
        let a = member("Sam", creator: true), b = member("Kai", joined: d(9))
        let s = makeGroup([a, b])
        XCTAssertEqual(rules.status(s, results: index, now: at(d(9), 12), today: d(9)).state, .paused)
    }

    func testLeaverStaysInThePeriodTheyLeave() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia", left: d(8))
        let s = makeGroup([a, b, c])
        done(a, d(8))
        let e = eval(s, day(d(8)), final(day(d(8))))
        XCTAssertEqual(e.progress.first { $0.name == "Mia" }?.state, .active, "left today without checking in: a miss today")
        XCTAssertEqual(e.outcome, .broken)
        XCTAssertNil(eval(s, day(d(9)), final(day(d(9)))).progress.first { $0.name == "Mia" }, "gone from tomorrow")
    }

    func testWeeklyLeaverIsJudgedOnTheFullTarget() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia", left: d(9))
        let s = makeGroup(.timesPerPeriod(.week, 3), [a, b, c])
        done(a, d(7), d(8), d(9)); done(c, d(7))
        let e = eval(s, week(d(7)), final(week(d(7))))
        let mia = e.progress.first { $0.name == "Mia" }
        XCTAssertEqual(mia?.target, 3); XCTAssertEqual(mia?.met, false)
        XCTAssertEqual(e.outcome, .broken, "1 of 3 met")
    }

    func testRejoinIsANewMembership() {
        let a = member("Sam", creator: true), b = member("Kai")
        let old = member("Mia", left: d(8)), again = member("Mia", joined: d(9))
        let s = makeGroup([a, b, old, again])
        let rows = eval(s, day(d(9)), at(d(9), 12)).progress.filter { $0.name == "Mia" }
        XCTAssertEqual(rows.map(\.state), [.joining])
    }

    func testFullPeriodBreakTakesThemOutPartialBreakLowersTheTarget() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia")
        let s = makeGroup([a, b, c])
        rules.onBreak = { m, _, _ in m == c.memberID }
        done(a, d(8)); done(b, d(8))
        let e = eval(s, day(d(8)), final(day(d(8))))
        XCTAssertEqual(e.progress.first { $0.name == "Mia" }?.state, .excused)
        XCTAssertEqual(e.outcome, .succeeded, "a set of 2, both met")
        // Weekly, 1 day off: target 3 -> 2, still in the set; the floor is 1.
        let w = makeGroup(.timesPerPeriod(.week, 3), [a, b, c])
        rules.onBreak = { m, _, day in m == c.memberID && day == LocalDay(year: 2026, month: 12, day: 8) }
        XCTAssertEqual(eval(w, week(d(7)), at(d(8), 12)).progress.first { $0.name == "Mia" }?.target, 2)
        let w1 = makeGroup(.timesPerPeriod(.week, 1), [a, b, c])
        XCTAssertEqual(eval(w1, week(d(7)), at(d(8), 12)).progress.first { $0.name == "Mia" }?.target, 1)
    }

    func testABreakApprovedLateStillShrinksTheSetAndCanFlipAProvisionalResult() {
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia")
        let s = makeGroup([a, b, c, member("Lena")])
        done(a, d(8)); done(b, d(8))
        XCTAssertEqual(eval(s, day(d(8)), at(d(8), 20)).allMet, false, "2 of 4, needs 3")
        rules.onBreak = { m, _, _ in m == c.memberID }        // approved in the evening, before final
        XCTAssertEqual(eval(s, day(d(8)), at(d(8), 21)).allMet, true, "2 of 3, needs 2")
    }

    // MARK: Own targets

    func testOwnTargetsAndTheChangeRules() {
        let start = d(30, 11)
        let a = member("Sam", creator: true, targets: [.init(from: start, target: 3)])
        let b = member("Kai", targets: [.init(from: start, target: 1)])
        let s = makeGroup(.timesPerPeriod(.week, 2), [a, b])
        done(b, d(8))
        let e = eval(s, week(d(7)), at(d(9), 12))
        XCTAssertEqual(e.progress.first { $0.name == "Sam" }?.target, 3)
        XCTAssertEqual(e.progress.first { $0.name == "Kai" }?.met, true)
    }

    func testLowerBeforeMetAppliesNowAfterMetWaits() {
        let a = member("Sam", creator: true, targets: [.init(from: d(30, 11), target: 3), .init(from: d(10), target: 2)])
        let s = makeGroup(.timesPerPeriod(.week, 3), [a, member("Kai")])
        done(a, d(7))
        XCTAssertEqual(eval(s, week(d(7)), at(d(10), 12)).progress.first { $0.name == "Sam" }?.target, 2, "lowered Thursday with 1 done")
        // Raise after met: from next week.
        let r = member("Mia", creator: true, targets: [.init(from: d(30, 11), target: 1), .init(from: d(10), target: 3)])
        let s2 = makeGroup(.timesPerPeriod(.week, 3), [r, member("Kai")])
        done(r, d(8))
        XCTAssertEqual(eval(s2, week(d(7)), at(d(10), 12)).progress.first { $0.name == "Mia" }?.target, 1)
        XCTAssertEqual(eval(s2, week(d(14)), at(d(14), 12)).progress.first { $0.name == "Mia" }?.target, 3)
        // Lower after met: also from next week (nothing to rescue, nothing changes now).
        let l = member("Lena", creator: true, targets: [.init(from: d(30, 11), target: 2), .init(from: d(10), target: 1)])
        let s3 = makeGroup(.timesPerPeriod(.week, 3), [l, member("Kai")])
        done(l, d(7), d(8))
        XCTAssertEqual(eval(s3, week(d(7)), at(d(10), 12)).progress.first { $0.name == "Lena" }?.target, 2)
    }

    func testTargetIsClampedAndOldBuildsUseTheGoalTarget() {
        let a = member("Sam", creator: true, targets: [.init(from: d(30, 11), target: 99)])
        let old = member("Kai")                       // no published target: an older build
        let s = makeGroup(.timesPerPeriod(.week, 2), [a, old])
        let e = eval(s, week(d(7)), at(d(8), 12))
        XCTAssertEqual(e.progress.first { $0.name == "Sam" }?.target, Schedule.maxTimes(.week))
        XCTAssertEqual(e.progress.first { $0.name == "Kai" }?.target, 2)
        XCTAssertEqual(MemberTargets.cleaned([.init(from: d(8), target: 0), .init(from: d(20), target: 2)], schedule: .timesPerPeriod(.week, 2), today: d(8)),
                       [.init(from: d(8), target: 1)], "clamped, and no future days")
    }

    func testAFinishedPeriodIsNeverJudgedAgain() {
        let a = member("Sam", creator: true, targets: [.init(from: d(30, 11), target: 1)]), b = member("Kai")
        var s = makeGroup(.timesPerPeriod(.week, 1), [a, b])
        done(a, d(1)); done(b, d(1))
        s.ledger = rules.extendLedger(s, results: index, now: at(d(9), 12), today: d(9))
        XCTAssertEqual(SharedStreakRules.fold(s.ledger).current, 1)
        // A later change dated inside that week (a late sync) does not reach it.
        s.members[0].targets = [.init(from: d(30, 11), target: 1), .init(from: d(2), target: 5)]
        XCTAssertEqual(SharedStreakRules.fold(rules.extendLedger(s, results: index, now: at(d(9), 12), today: d(9))).current, 1)
    }

    func testMemberTargetsUpdate() {
        XCTAssertEqual(MemberTargets.updated(nil, current: 3, joinDay: d(1), today: d(8)), [.init(from: d(1), target: 3)])
        let l = [SharedStreakGoal.TargetChange(from: d(1), target: 3)]
        XCTAssertEqual(MemberTargets.updated(l, current: 3, joinDay: d(1), today: d(8)), l)
        XCTAssertEqual(MemberTargets.updated(l, current: 2, joinDay: d(1), today: d(8)), l + [.init(from: d(8), target: 2)])
        XCTAssertEqual(MemberTargets.updated(l + [.init(from: d(8), target: 2)], current: 4, joinDay: d(1), today: d(8)),
                       l + [.init(from: d(8), target: 4)], "a second change the same day replaces the first")
        XCTAssertEqual(MemberTargets.updated([.init(from: d(8), target: 3)], current: 2, joinDay: d(8), today: d(8)), [.init(from: d(8), target: 2)])
    }

    func testOtherMembersResultNeverChangesMyStreakRows() {
        let a = member("Sam", creator: true), b = member("Kai")
        let s = makeGroup([a, b])
        done(b, d(8))
        XCTAssertEqual(eval(s, day(d(8)), at(d(8), 20)).progress.first { $0.name == "Sam" }?.done, 0)
    }

    // MARK: Rule per period and migration

    func testRulePerPeriod() {
        var g = SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: d(1, 11), firstWeekday: 2)
        g.ruleChanges = [.init(from: d(9), rule: "majority")]
        XCTAssertEqual(g.rule(at: d(8)), .allActive)
        XCTAssertEqual(g.rule(at: d(9)), .majority)
        let a = member("Sam", creator: true), b = member("Kai"), c = member("Mia")
        var s = makeGroup(rule: .allActive, [a, b, c]); s.goal = g
        done(a, d(8)); done(b, d(8)); done(a, d(9)); done(b, d(9))
        XCTAssertEqual(eval(s, day(d(8)), final(day(d(8)))).outcome, .broken, "before the switch: everyone")
        XCTAssertEqual(eval(s, day(d(9)), final(day(d(9)))).outcome, .succeeded, "after: 2 of 3")
    }

    func testMigrationOnTheOwnersPhone() {
        let g = SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: d(1, 11), firstWeekday: 2)
        let m = g.migrated(today: d(8))
        XCTAssertEqual(m?.ruleChanges, [.init(from: d(9), rule: "majority")])
        XCTAssertEqual(m?.rule, .allActive, "the written rule stays until the switch day (build 140 keeps working)")
        XCTAssertNil(m?.migrated(today: d(8)), "nothing more the same day")
        XCTAssertEqual(m?.migrated(today: d(9))?.rule, .majority, "on the switch day older builds turn read-only")
        // Weekly: from next Monday; owner offline for days: from the period after the day they come back.
        let w = SharedStreakGoal(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 2), startDay: d(1, 11), firstWeekday: 2)
        XCTAssertEqual(w.migrated(today: d(9))?.ruleChanges.first?.from, d(14))
        XCTAssertEqual(w.migrated(today: d(16))?.ruleChanges.first?.from, d(21))
        // Not started yet: majority at once. Already majority: nothing.
        let future = SharedStreakGoal(name: "Run", emoji: "🏃", schedule: .daily, startDay: d(20), firstWeekday: 2)
        XCTAssertEqual(future.migrated(today: d(8))?.rule, .majority)
        XCTAssertNil(SharedStreakGoal(name: "Run", emoji: "🏃", schedule: .daily, rule: .majority, startDay: d(1), firstWeekday: 2).migrated(today: d(8)))
    }

    func testPayloadRoundTripAndOldBuilds() {
        var s = makeGroup(rule: .allActive, [member("Sam", creator: true)])
        s.goal.ruleChanges = [.init(from: d(9), rule: "majority")]
        let p = SharedRecordRules.payload(s, owner: "_owner")
        XCTAssertEqual(p.rule, "allActive")
        let back = SharedRecordRules.goal(p, streakID: s.id)
        XCTAssertEqual(back?.goal.ruleChanges, s.goal.ruleChanges)
        XCTAssertEqual(back?.unsupported, false)
        // A payload from before build 141 (no ruleChanges key) still reads.
        var old = p; old.ruleChanges = nil
        let data = try! JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("ruleChanges"))
        XCTAssertEqual(SharedRecordRules.goal(try! JSONDecoder().decode(SharedGoalPayload.self, from: data), streakID: s.id)?.goal.ruleChanges, [])
        // A rule from a newer phone in ruleChanges: read-only here.
        var newer = p; newer.ruleChanges = [.init(from: d(9), rule: "groupTotal")]
        XCTAssertEqual(SharedRecordRules.goal(newer, streakID: s.id)?.unsupported, true)
        // The local file keeps the switches.
        let enc = try! JSONEncoder().encode(s.goal)
        XCTAssertEqual(try! JSONDecoder().decode(SharedStreakGoal.self, from: enc).ruleChanges, s.goal.ruleChanges)
    }

    func testMajorityGoalAllowsAnotherCountWhenLinking() {
        let mine = Habit(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3))
        let g = SharedStreakGoal(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 2), rule: .majority, startDay: d(1), firstWeekday: 2)
        XCTAssertTrue(SharedStreakPeriods.isCompatible(mine, g))
        var old = g; old.rule = .allActive
        XCTAssertFalse(SharedStreakPeriods.isCompatible(mine, old))
    }

    func testHandOffRefusesAnOldBuildSuccessor() {
        let me = member("Sam", creator: true, targets: [.init(from: d(1), target: 1)])
        var oldKai = member("Kai"); oldKai.userID = "_kai"
        var s = makeGroup([me, oldKai])
        let next = PublicMember(userID: "_kai", name: "Kai", signingKey: Data(), agreementKey: Data(), state: .approved, joinedAt: Date(),
                                joinDay: d(1, 11), timeZoneID: "UTC")
        XCTAssertTrue(PublicStreakSync.isOutdatedSuccessor(next, in: s))
        s.members[1].targets = [.init(from: d(1), target: 1)]
        XCTAssertFalse(PublicStreakSync.isOutdatedSuccessor(next, in: s))
        s.goal.rule = .allActive
        s.members[1].targets = nil
        XCTAssertFalse(PublicStreakSync.isOutdatedSuccessor(next, in: s), "an old-rule group hands off as before")
    }
}
