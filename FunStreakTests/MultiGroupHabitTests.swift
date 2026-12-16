import XCTest
@testable import FunStreak

/// One habit in two groups (docs/MULTI_GROUP_HABIT_PLAN.md): the same check-in, each group judged on its own; leaving one
/// group keeps the other; an incompatible schedule is refused; deleting the habit leaves both groups "habit deleted".
/// Placeholder names. December 2026: Tue 8.
final class MultiGroupHabitTests: XCTestCase {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private func d(_ day: Int, _ month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }

    private func member(_ name: String, habit: UUID = UUID(), me: Bool = false, creator: Bool = false) -> SharedStreakMember {
        var m = SharedStreakMember(memberID: me ? AppData.meID : UUID(), userID: name, name: name, habitID: habit, joinDay: d(1, 11),
                                   isCreator: creator, timeZoneID: la.identifier)
        m.heartbeatDays = Set((0..<60).map { d(1, 11).adding($0) })
        return m
    }

    private func group(_ name: String, _ members: [SharedStreakMember]) -> SharedStreak {
        SharedStreak(id: UUID(), goal: SharedStreakGoal(name: name, emoji: "🌙", schedule: .daily, rule: .majority, startDay: d(2, 11),
                                                        firstWeekday: 2),
                     members: members, createdDay: d(2, 11))
    }

    private func done(_ m: SharedStreakMember, _ day: LocalDay, into results: inout [DayResult]) {
        results.append(DayResult(memberID: m.memberID, habitID: m.habitID, day: day, status: .done, updatedAt: Date(), timeZoneID: la.identifier))
    }

    /// My one check-in counts for both groups. Adventure Buddies has a majority (me + Mia of 3), Work Friends does not
    /// (me alone of 3): one keeps its streak, the other breaks, from the same day result.
    func testOneCheckInEachGroupJudgesItsOwnMajority() {
        let sleep = UUID()
        let meA = member("me", habit: sleep, me: true, creator: true), mia = member("Mia"), kai = member("Kai")
        let meB = member("me", habit: sleep, me: true, creator: true), sam = member("Sam"), lena = member("Lena")
        let a = group("Adventure Buddies", [meA, mia, kai]), b = group("Work Friends", [meB, sam, lena])
        var results: [DayResult] = []
        done(meA, d(8), into: &results)                              // ONE result: my habit, one day
        done(mia, d(8), into: &results)
        let rules = SharedStreakRules(), index = ResultIndex.index(results)
        let final = d(8).start(in: la).addingTimeInterval(61 * 3600)
        let p = SharedStreakPeriod(start: d(8), end: d(8))
        XCTAssertEqual(results.filter { $0.memberID == AppData.meID }.count, 1, "one check-in")
        XCTAssertEqual(rules.evaluate(a, period: p, results: index, now: final).outcome, .succeeded, "Adventure Buddies: 2 of 3")
        XCTAssertEqual(rules.evaluate(b, period: p, results: index, now: final).outcome, .broken, "Work Friends: 1 of 3")
    }

    @MainActor private func model() -> AppModel {
        AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime())
    }

    /// Both groups are found for the habit; leaving one keeps the habit, its check-in and the other group.
    @MainActor func testLeavingOneGroupKeepsTheOther() async {
        let m = model()
        let h = m.addHabit(name: "Sleep Early", emoji: "🌙")
        let a = group("Adventure Buddies", [member("me", habit: h.id, me: true, creator: true)])
        let b = group("Work Friends", [member("me", habit: h.id, me: true, creator: true)])
        m.commit { $0.sharedStreaks = [a, b] }
        m.toggleToday(habit: h.id)
        XCTAssertEqual(Set(m.sharedStreaks(linkedTo: h.id).map(\.id)), [a.id, b.id])
        _ = await m.leaveSharedStreak(a.id)                          // a local group I am alone in: removed from this phone
        XCTAssertEqual(m.sharedStreaks(linkedTo: h.id).map(\.id), [b.id], "the other group stays")
        XCTAssertNotNil(m.habit(h.id), "the habit stays")
        XCTAssertTrue(m.isCheckedInToday(habit: h.id), "the check-in stays")
    }

    /// Join rule: a habit already in another group may count here too; another schedule (or a limit habit) may not.
    @MainActor func testJoinNeedsACompatibleScheduleNotAFreeHabit() {
        let m = model()
        let daily = m.addHabit(name: "Sleep Early", emoji: "🌙")
        m.commit { $0.sharedStreaks = [self.group("Adventure Buddies", [self.member("me", habit: daily.id, me: true, creator: true)])] }
        let dailyGoal = SharedStreakGoal(name: "Work Friends", emoji: "🌙", schedule: .daily, rule: .majority, startDay: d(2, 11), firstWeekday: 2)
        let weeklyGoal = SharedStreakGoal(name: "Gym", emoji: "🏋", schedule: .timesPerPeriod(.week, 3), rule: .majority, startDay: d(2, 11),
                                          firstWeekday: 2)
        XCTAssertNil(m.joinLinkProblem(habit: daily.id, goal: dailyGoal), "already in a group, same schedule: allowed")
        XCTAssertEqual(m.joinLinkProblem(habit: daily.id, goal: weeklyGoal),
                       tr("This habit has a different schedule. Make a new habit for this group."))
        let weekly = m.addHabit(name: "Gym", emoji: "🏋")
        m.upsertHabit(Habit(id: weekly.id, name: "Gym", emoji: "🏋", schedule: .timesPerPeriod(.week, 2)))
        XCTAssertNil(m.joinLinkProblem(habit: weekly.id, goal: weeklyGoal), "weekly with weekly: own target in a majority group")
    }

    /// Deleting the habit: both groups stay, each says my habit is gone (relink or leave); nothing else changes.
    @MainActor func testDeletingTheHabitLeavesBothGroups() {
        let m = model()
        let h = m.addHabit(name: "Sleep Early", emoji: "🌙")
        let a = group("Adventure Buddies", [member("me", habit: h.id, me: true, creator: true), member("Mia")])
        let b = group("Work Friends", [member("me", habit: h.id, me: true, creator: true), member("Sam")])
        m.commit { $0.sharedStreaks = [a, b] }
        m.deleteHabit(h.id)
        XCTAssertEqual(m.data.sharedStreaks.count, 2)
        XCTAssertTrue(m.data.sharedStreaks.allSatisfy { m.isMyHabitMissing($0) }, "each group offers relink or leave")
        let other = m.addHabit(name: "Sleep 2", emoji: "😴")
        m.relinkSharedStreak(a.id, habit: other.id)
        m.relinkSharedStreak(b.id, habit: other.id)
        XCTAssertEqual(m.sharedStreaks(linkedTo: other.id).count, 2, "one new habit can be relinked to both groups")
    }
}
