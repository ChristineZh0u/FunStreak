import XCTest
@testable import FunStreak

/// Plan §3.9 cases. Numbers in test names match the plan's table.
final class GroupStreakRulesTests: XCTestCase {
    private let la = "America/Los_Angeles"
    private let rules = GroupStreakRules()
    private let habitA = UUID(), habitB = UUID(), habitC = UUID()
    private let alice = UUID(), bob = UUID()

    private func day(_ d: Int, month: Int = 3) -> LocalDay { LocalDay(year: 2026, month: month, day: d) }

    private func member(_ id: UUID, joined: LocalDay, tz: String? = nil, left: LocalDay? = nil,
                        state: MembershipState = .approved, heartbeats: Set<LocalDay>? = nil) -> Membership {
        Membership(memberID: id, name: id == alice ? "Alice" : "Bob", joinedAt: Date(), joinDay: joined, leftDay: left,
                   state: state, isDemo: false, timeZoneID: tz ?? la,
                   heartbeatDays: heartbeats ?? Set((0...60).map { joined.adding($0) }))
    }

    private func link(_ m: UUID, _ h: UUID, from: LocalDay, until: LocalDay? = nil, sleep: Bool = false,
                      history: Bool = true) -> GroupLink {
        GroupLink(memberID: m, habitID: h, isSleep: sleep, linkedDay: from, unlinkedDay: until, showHistory: history)
    }

    private func done(_ m: UUID, _ h: UUID, _ d: LocalDay, tz: String? = nil, status: ResultStatus = .done,
                      settled: Bool = false) -> DayResult {
        DayResult(memberID: m, habitID: h, day: d, status: status, updatedAt: Date(), timeZoneID: tz ?? la, settled: settled)
    }

    private func group(created: LocalDay, members: [Membership], links: [GroupLink], ledger: [FlameDay] = []) -> FriendGroup {
        FriendGroup(name: "Fam", createdAt: Date(), createdDay: created, members: members, links: links, ledger: ledger)
    }

    /// Long after every day in March, so all days are final by timeout.
    private let later = LocalDay(year: 2026, month: 5, day: 1).start(in: TimeZone(identifier: "America/Los_Angeles")!)

    private func flame(_ g: FriendGroup, _ results: [DayResult], today: LocalDay, now: Date? = nil) -> Int {
        rules.flameStatus(g, results: GroupStreakRules.index(results), now: now ?? later, today: today).flame
    }

    // 1, 2
    func test01_02_shownStreakCarriesOverOrStartsAtJoin() {
        let today = day(31)
        let forty = Set((0..<40).map { today.adding(-$0) })
        XCTAssertEqual(GroupStreakRules.shownStreak(successDays: forty, today: today, joinDay: today.adding(-3), showHistory: true), 40)
        XCTAssertEqual(GroupStreakRules.shownStreak(successDays: forty, today: today, joinDay: today.adding(-3), showHistory: false), 4)
        XCTAssertEqual(DayStreak.current(forty, today: today), 40)   // the habit's own streak is unchanged
    }

    // 3, 4
    func test03_04_joinMidFlameCountsFromNextFullDay() {
        let a = member(alice, joined: day(1))
        let b = member(bob, joined: day(10))
        let g = group(created: day(1), members: [a, b],
                      links: [link(alice, habitA, from: day(1)), link(bob, habitB, from: day(10))])
        var results = (2...11).map { done(alice, habitA, day($0)) }
        // Bob does nothing on his join day: the flame still grows.
        XCTAssertEqual(flame(g, results.filter { $0.day <= day(10) }, today: day(10)), 9)
        // Day 11 Bob counts and missed it: the flame resets.
        XCTAssertEqual(flame(g, results, today: day(11)), 0)
        results.append(done(bob, habitB, day(11)))
        XCTAssertEqual(flame(g, results, today: day(11)), 10)
    }

    // 5
    func test05_habitLinkedMidDayCountsFromNextDay() {
        let g = group(created: day(1), members: [member(alice, joined: day(1))],
                      links: [link(alice, habitA, from: day(1)), link(alice, habitB, from: day(5))])
        var results = (2...6).map { done(alice, habitA, day($0)) }
        XCTAssertEqual(flame(g, results, today: day(5)), 4)            // day 5 needs only habit A
        XCTAssertEqual(flame(g, results, today: day(6)), 0)            // day 6 needs both
        results.append(done(alice, habitB, day(6)))
        XCTAssertEqual(flame(g, results, today: day(6)), 5)
    }

    // 6, 7
    func test06_07_leaveDayCountsOnlyIfDone() {
        let a = member(alice, joined: day(1))
        let links = [link(alice, habitA, from: day(1)), link(bob, habitB, from: day(1))]
        let base = (2...6).flatMap { [done(alice, habitA, day($0)), done(bob, habitB, day($0))] }
        // Bob leaves on day 5 after finishing: counted on 5, not on 6.
        let g1 = group(created: day(1), members: [a, member(bob, joined: day(1), left: day(5))], links: links)
        let r1 = base.filter { !($0.memberID == bob && $0.day == day(6)) }
        XCTAssertEqual(flame(g1, r1, today: day(6)), 5)
        // Bob leaves on day 5 before finishing: day 5 skips him, no break.
        let r2 = base.filter { !($0.memberID == bob && $0.day >= day(5)) }
        XCTAssertEqual(flame(g1, r2, today: day(6)), 5)
    }

    // 8, 9
    func test08_09_unlinkAndEveryoneUnlinked() {
        let a = member(alice, joined: day(1))
        let g = group(created: day(1), members: [a],
                      links: [link(alice, habitA, from: day(1)), link(alice, habitB, from: day(1), until: day(4))])
        let results = (2...6).map { done(alice, habitA, day($0)) } + (2...3).map { done(alice, habitB, day($0)) }
        XCTAssertEqual(flame(g, results, today: day(6)), 5)   // habit B not needed from its unlink day on
        let none = group(created: day(1), members: [a], links: [link(alice, habitA, from: day(1), until: day(3))])
        let r = (2...2).map { done(alice, habitA, day($0)) }
        XCTAssertEqual(flame(none, r, today: day(6)), 1)       // days 3-6 are pauses: no growth, no break
        XCTAssertEqual(rules.groupDay(none, day: day(5), results: GroupStreakRules.index(r), now: later), .pause)
    }

    // 10
    func test10_tokyoAndNewYorkUseTheirOwnLocalDay() {
        let tokyo = "Asia/Tokyo", ny = "America/New_York"
        let g = group(created: day(1), members: [member(alice, joined: day(1), tz: tokyo), member(bob, joined: day(1), tz: ny)],
                      links: [link(alice, habitA, from: day(1)), link(bob, habitB, from: day(1))])
        let r = GroupStreakRules.index([done(alice, habitA, day(5), tz: tokyo), done(bob, habitB, day(5), tz: ny)])
        let tokyoEnd = day(5).end(in: TimeZone(identifier: tokyo)!)
        let nyEnd = day(5).end(in: TimeZone(identifier: ny)!)
        XCTAssertEqual(rules.groupDay(g, day: day(5), results: r, now: tokyoEnd.addingTimeInterval(60)), .waiting([bob]))
        XCTAssertEqual(rules.groupDay(g, day: day(5), results: r, now: nyEnd.addingTimeInterval(60)), .final(counted: 2, complete: true))
    }

    // 11
    func test11_sleepNightFinalOnlyWhenSettled() {
        let g = group(created: day(1), members: [member(alice, joined: day(1))], links: [link(alice, habitA, from: day(1), sleep: true)])
        let evening = day(5).start(in: TimeZone(identifier: la)!).addingTimeInterval(30 * 3600)   // 06:00 next morning
        let tapped = GroupStreakRules.index([done(alice, habitA, day(5))])
        XCTAssertEqual(rules.groupDay(g, day: day(5), results: tapped, now: evening), .waiting([alice]))
        let passed = GroupStreakRules.index([done(alice, habitA, day(5), status: .passed, settled: true)])
        XCTAssertEqual(rules.groupDay(g, day: day(5), results: passed, now: evening), .final(counted: 1, complete: true))
        let failed = GroupStreakRules.index([done(alice, habitA, day(5), status: .failed, settled: true)])
        XCTAssertEqual(rules.groupDay(g, day: day(5), results: failed, now: evening), .final(counted: 1, complete: false))
    }

    // 12
    func test12_dateLineFlights() {
        // Honolulu → Tokyo skips a date: the run is not broken.
        let east = [(day(1), "Pacific/Honolulu"), (day(3), "Asia/Tokyo")]
        let skipped = DayStreak.skippedDays(east.map { (day: $0.0, timeZoneID: $0.1) })
        XCTAssertEqual(skipped, [day(2)])
        XCTAssertEqual(DayStreak.current([day(1), day(3)], today: day(3), skipped: skipped), 2)
        // Tokyo → Honolulu lives a date twice: it counts once, and nothing is skipped.
        let west = [(day(1), "Asia/Tokyo"), (day(2), "Pacific/Honolulu")]
        XCTAssertTrue(DayStreak.skippedDays(west.map { (day: $0.0, timeZoneID: $0.1) }).isEmpty)
        XCTAssertEqual(DayStreak.current([day(1), day(2), day(2)], today: day(2)), 2)
        // A normal gap is still a miss.
        XCTAssertTrue(DayStreak.skippedDays([(day: day(1), timeZoneID: la), (day: day(3), timeZoneID: la)]).isEmpty)
    }

    // 14
    func test14_groupCreatedTodayHasNoFlame() {
        let g = group(created: day(9), members: [member(alice, joined: day(9))], links: [link(alice, habitA, from: day(9))])
        let status = rules.flameStatus(g, results: GroupStreakRules.index([done(alice, habitA, day(9))]), now: later, today: day(9))
        XCTAssertEqual(status.flame, 0)
        XCTAssertEqual(rules.groupDay(g, day: day(9), results: [:], now: later), .pause)
    }

    // 15
    func test15_missingResultBecomesAMissAfter36Hours() {
        let g = group(created: day(1), members: [member(alice, joined: day(1))], links: [link(alice, habitA, from: day(1))])
        let end = day(5).end(in: TimeZone(identifier: la)!)
        XCTAssertEqual(rules.groupDay(g, day: day(5), results: [:], now: end.addingTimeInterval(36 * 3600 - 1)), .waiting([alice]))
        XCTAssertEqual(rules.groupDay(g, day: day(5), results: [:], now: end.addingTimeInterval(36 * 3600)), .final(counted: 1, complete: false))
    }

    // 16
    func test16_inactiveAfterThreeQuietDaysAndBack() {
        let quiet: Set<LocalDay> = Set((1...4).map { day($0) }).union([day(8)])   // seen 1-4, away 5-7, back on 8
        let m = member(alice, joined: day(1), heartbeats: quiet)
        XCTAssertFalse(rules.isInactive(m, day: day(7)))   // only 2 quiet days before day 7
        XCTAssertTrue(rules.isInactive(m, day: day(8)))    // 5, 6, 7 quiet: the return day itself is not counted
        XCTAssertFalse(rules.isInactive(m, day: day(9)))   // counts again from the next full day
        let g = group(created: day(1), members: [m, member(bob, joined: day(1))],
                      links: [link(alice, habitA, from: day(1)), link(bob, habitB, from: day(1))])
        let r = GroupStreakRules.index((2...8).map { done(bob, habitB, day($0)) } + (2...4).map { done(alice, habitA, day($0)) })
        XCTAssertEqual(rules.groupDay(g, day: day(8), results: r, now: later), .final(counted: 1, complete: true))
    }

    // 17
    func test17_finalDaysAreWriteOnce() {
        let stored = done(alice, habitA, day(5), status: .failed, settled: true)
        let edit = done(alice, habitA, day(5), status: .passed, settled: true)
        XCTAssertEqual(ResultMerge.accept(incoming: edit, existing: stored, dayIsFinal: true), stored)
        // A ledger entry never changes, even if results change later.
        let g = group(created: day(1), members: [member(alice, joined: day(1))], links: [link(alice, habitA, from: day(1))],
                      ledger: [FlameDay(day: day(2), countedMembers: 1, complete: true)])
        let ledger = rules.extendLedger(g, results: [:], now: later, today: day(3))
        XCTAssertEqual(ledger.first, FlameDay(day: day(2), countedMembers: 1, complete: true))
        XCTAssertEqual(ledger.count, 2)
    }

    // 18
    func test18_mergeUncheckWinsBeforeSettleFailWinsAfter() {
        var checked = done(alice, habitA, day(5)); checked.updatedAt = Date(timeIntervalSince1970: 100)
        var unchecked = done(alice, habitA, day(5), status: .none); unchecked.updatedAt = Date(timeIntervalSince1970: 200)
        XCTAssertEqual(ResultMerge.merge(checked, unchecked).status, .none)
        XCTAssertEqual(ResultMerge.merge(unchecked, checked).status, .none)
        var fail = done(alice, habitA, day(5), status: .failed, settled: true); fail.updatedAt = Date(timeIntervalSince1970: 100)
        var pass = done(alice, habitA, day(5), status: .passed, settled: true); pass.updatedAt = Date(timeIntervalSince1970: 300)
        XCTAssertEqual(ResultMerge.merge(pass, fail).status, .failed)
        XCTAssertEqual(ResultMerge.merge(unchecked, pass).status, .passed)   // settled beats unsettled
    }

    // 19
    func test19_ledgerKeepsFlameWhenLeaverDataIsGone() {
        let links = [link(alice, habitA, from: day(1)), link(bob, habitB, from: day(1))]
        var g = group(created: day(1), members: [member(alice, joined: day(1)), member(bob, joined: day(1))], links: links)
        let results = (2...6).flatMap { [done(alice, habitA, day($0)), done(bob, habitB, day($0))] }
        g.ledger = rules.extendLedger(g, results: GroupStreakRules.index(results), now: later, today: day(6))
        XCTAssertEqual(GroupStreakRules.flame(g.ledger), 5)
        // Bob leaves: his membership, links and results are deleted. History stays.
        g.members.removeAll { $0.memberID == bob }
        g.links.removeAll { $0.memberID == bob }
        let left = results.filter { $0.memberID == alice }
        XCTAssertEqual(rules.flameStatus(g, results: GroupStreakRules.index(left), now: later, today: day(6)).flame, 5)
        XCTAssertFalse(g.ledger.description.contains("Bob"))   // anonymous: no names, no habits
    }

    // 23
    func test23_pendingMemberIsNotCounted() {
        let g = group(created: day(1), members: [member(alice, joined: day(1)), member(bob, joined: day(1), state: .pending)],
                      links: [link(alice, habitA, from: day(1)), link(bob, habitB, from: day(1))])
        let r = GroupStreakRules.index((2...4).map { done(alice, habitA, day($0)) })
        XCTAssertEqual(rules.groupDay(g, day: day(3), results: r, now: later), .final(counted: 1, complete: true))
        XCTAssertEqual(flame(g, Array(r.values), today: day(4)), 3)
    }
}
