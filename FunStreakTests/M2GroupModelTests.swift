import XCTest
@testable import FunStreak

/// M2: what the group screens show, on local data.
final class M2GroupModelTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Los_Angeles")!
    private var clock = Date()

    private func date(_ d: Int, _ h: Int = 12) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c.date(from: DateComponents(year: 2026, month: 3, day: d, hour: h))!
    }

    private func makeModel() -> AppModel {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: c),
                        nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.clock })
    }

    func testPendingJoinerIsHiddenUntilAllowedThenCountsFromNextDay() {
        clock = date(10)
        let model = makeModel()
        let run = model.addHabit(name: "Run", emoji: "🏃")
        let g = model.addGroup(name: "Fam", habitIDs: [run.id], demoMembers: [])
        model.addPendingDemoMember(group: g.id, name: "Ana")
        var group = model.group(g.id)!
        let ana = group.members.first { $0.name == "Ana" }!
        XCTAssertEqual(ana.state, .pending)
        XCTAssertFalse(model.leaderboard(group).contains { $0.member.memberID == ana.memberID })

        model.approve(group: g.id, member: ana.memberID)
        group = model.group(g.id)!
        XCTAssertTrue(model.leaderboard(group).contains { $0.member.memberID == ana.memberID })
        XCTAssertEqual(group.links(of: ana.memberID).map(\.habitID), [run.id])   // pretend person gets my habits
        // Ana joined on the 10th: she is first counted on the 11th.
        XCTAssertFalse(model.rules.isCounted(group.members.first { $0.memberID == ana.memberID }!, in: group,
                                             day: LocalDay(year: 2026, month: 3, day: 10), results: [:]))
    }

    func testDeclineRemovesTheRequest() {
        clock = date(10)
        let model = makeModel()
        let g = model.addGroup(name: "Fam", habitIDs: [], demoMembers: [])
        model.addPendingDemoMember(group: g.id, name: "Ana")
        let ana = model.group(g.id)!.members.first { $0.name == "Ana" }!
        model.decline(group: g.id, member: ana.memberID)
        XCTAssertEqual(model.group(g.id)!.members.count, 1)
    }

    func testLinkUnlinkAndPrivacy() {
        clock = date(10)
        let model = makeModel()
        let run = model.addHabit(name: "Run", emoji: "🏃")
        let g = model.addGroup(name: "Fam", habitIDs: [], demoMembers: [])
        model.setLinked(group: g.id, habit: run.id, true)
        XCTAssertTrue(model.isLinked(group: model.group(g.id)!, habit: run.id))
        model.setLinked(group: g.id, habit: run.id, false)          // same day: dropped
        XCTAssertTrue(model.group(g.id)!.links.isEmpty)
        model.setLinked(group: g.id, habit: run.id, true)
        clock = date(12)
        model.setLinked(group: g.id, habit: run.id, false)          // later day: kept with an unlink date
        let link = model.group(g.id)!.links.first!
        XCTAssertEqual(link.unlinkedDay, LocalDay(year: 2026, month: 3, day: 12))
        model.setLinked(group: g.id, habit: run.id, true)
        model.setPrivacy(group: g.id, habit: run.id, showHistory: false, showBedtime: true)
        let open = model.group(g.id)!.links.first { $0.unlinkedDay == nil }!
        XCTAssertFalse(open.showHistory)
        XCTAssertTrue(open.showBedtime)
    }

    func testSuggestedGoalAddsAndLinksAHabitWithinTheRule() {
        clock = date(10)
        let model = makeModel()
        let g = model.addGroup(name: "Fam", habitIDs: [], demoMembers: [],
                               suggestedGoal: SuggestedGoal(name: "Sleep on time", emoji: "😴", latestBedtimeMinutes: 22 * 60))
        let habit = model.addSuggestedHabit(group: g.id)!
        XCTAssertEqual(habit.sleep?.bedtimeMinutes, 22 * 60)        // default 23:00 lowered to the rule
        XCTAssertTrue(model.isLinked(group: model.group(g.id)!, habit: habit.id))
    }

    @MainActor
    func testBedtimeRuleBlocksSaveAndNamesTheGroup() {
        clock = date(10)
        let model = makeModel()
        let sleep = model.addHabit(name: "Sleep", emoji: "😴", sleep: SleepSettings())
        model.addGroup(name: "Family", habitIDs: [sleep.id], demoMembers: [],
                       suggestedGoal: SuggestedGoal(name: "Sleep on time", emoji: "😴", latestBedtimeMinutes: 60))
        model.addGroup(name: "Friends", habitIDs: [sleep.id], demoMembers: [],
                       suggestedGoal: SuggestedGoal(name: "Sleep on time", emoji: "😴", latestBedtimeMinutes: 23 * 60 + 30))
        XCTAssertEqual(model.bedtimeRule(for: sleep.id)?.group, "Friends")

        let draft = HabitEditorState(habit: model.habit(sleep.id))
        draft.sleep.bedtimeMinutes = 30          // 00:30 is later than 23:30
        XCTAssertFalse(draft.save(into: model))
        XCTAssertTrue(draft.problem?.contains("Friends") == true)
        XCTAssertEqual(model.habit(sleep.id)?.sleep?.bedtimeMinutes, 23 * 60)   // not saved
        draft.sleep.bedtimeMinutes = 23 * 60 + 15
        _ = draft.save(into: model)   // may still report that Screen Time is off; the habit is saved
        XCTAssertEqual(model.habit(sleep.id)?.sleep?.bedtimeMinutes, 23 * 60 + 15)
        XCTAssertFalse(draft.problem?.contains("Friends") == true)
    }

    func testChipStatesAndHeartbeat() {
        clock = date(10, 21)
        let model = makeModel()
        let run = model.addHabit(name: "Run", emoji: "🏃")
        let sleep = model.addHabit(name: "Sleep", emoji: "😴", sleep: SleepSettings())
        let g = model.addGroup(name: "Fam", habitIDs: [run.id, sleep.id], demoMembers: ["Sam"])
        let sam = model.group(g.id)!.members.first { $0.name == "Sam" }!.memberID
        XCTAssertEqual(model.chipState(habit: run.id, member: sam), .notYet)
        model.toggleToday(habit: run.id, member: sam)
        model.toggleToday(habit: sleep.id, member: sam)
        XCTAssertEqual(model.chipState(habit: run.id, member: sam), .done)
        XCTAssertEqual(model.chipState(habit: sleep.id, member: sam), .waiting)   // went to bed, not settled
        // Sam is seen today; after 3 quiet days Sam is inactive.
        clock = date(14)
        XCTAssertTrue(model.isInactive(model.group(g.id)!.members.first { $0.memberID == sam }!))
        model.toggleToday(habit: run.id, member: sam)
        XCTAssertTrue(model.isInactive(model.group(g.id)!.members.first { $0.memberID == sam }!))  // back today, counts tomorrow
        clock = date(15)
        XCTAssertFalse(model.isInactive(model.group(g.id)!.members.first { $0.memberID == sam }!))
    }

    func testLeaderboardRanksByTopStreakAndFlameGrows() {
        clock = date(10)
        let model = makeModel()
        let run = model.addHabit(name: "Run", emoji: "🏃")
        let g = model.addGroup(name: "Fam", habitIDs: [run.id], demoMembers: ["Sam"])
        let sam = model.group(g.id)!.members.first { $0.name == "Sam" }!.memberID
        for d in 11...13 {
            clock = date(d)
            model.toggleToday(habit: run.id)
            model.toggleToday(habit: run.id, member: sam)
        }
        clock = date(14)
        model.toggleToday(habit: run.id, member: sam)
        model.refresh()
        let group = model.group(g.id)!
        XCTAssertEqual(model.leaderboard(group).first?.member.memberID, sam)
        XCTAssertEqual(model.leaderboard(group).first?.current, 4)
        XCTAssertEqual(model.flameStatus(group).flame, 3)        // days 11-13 final; day 14 still open
        XCTAssertEqual(group.ledger.filter { $0.countedMembers > 0 }.count, 3)
    }

    func testNoICloudProviderIsInjectable() async {
        struct NoAccount: ICloudStatusProviding { func isSignedIn() async -> Bool { false } }
        let signedIn = await NoAccount().isSignedIn()
        XCTAssertFalse(signedIn)
    }
}
