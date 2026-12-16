import XCTest
@testable import FunStreak

/// Group page > Change my habit: the group's finished days stay, my streak for the group follows the new habit, the old
/// habit is kept, and the join rule (compatible schedule) applies. Placeholder people Me, Mia. December 2026, Los Angeles.
final class ChangeMyHabitTests: XCTestCase {
    private let la = TimeZone(identifier: "America/Los_Angeles")!
    private func d(_ day: Int) -> LocalDay { LocalDay(year: 2026, month: 12, day: day) }

    @MainActor private func model(now: Date, habits: [Habit]) -> AppModel {
        let repo = InMemoryRepository()
        try? repo.save(AppData(habits: habits, groups: [], results: []))
        var c = Calendar(identifier: .gregorian); c.timeZone = la
        return AppModel(repository: repo, calculator: StreakCalculator(calendar: c), nightStore: InMemoryNightStore(),
                        screenTime: NoScreenTime(), now: { now }, backend: nil, publicStore: nil, keyStore: InMemoryKeyStore())
    }

    /// A local group (me + Mia, daily, majority) with 7 finished days counted from "Read". Switching to "Read 2" (no history)
    /// keeps the group's best of 7, my streak shown is now Read 2's (0), and Read keeps its days.
    @MainActor func testSwitchKeepsTheGroupsPastAndFollowsTheNewHabit() throws {
        let read = Habit(name: "Read", emoji: "📖"), read2 = Habit(name: "Read 2", emoji: "📕")
        let now = d(10).start(in: la).addingTimeInterval(12 * 3600)
        let m = model(now: now, habits: [read, read2])
        var mia = SharedStreakMember(memberID: UUID(), userID: "_mia", name: "Mia", habitID: UUID(), joinDay: d(1), timeZoneID: la.identifier)
        mia.heartbeatDays = Set((0..<12).map { d(1).adding($0) })
        var me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Me", habitID: read.id, joinDay: d(1), isCreator: true,
                                    timeZoneID: la.identifier)
        me.heartbeatDays = mia.heartbeatDays
        let s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily, rule: .majority,
                                                                startDay: d(1), firstWeekday: 2),
                             members: [me, mia], createdDay: d(1))
        m.commit { data in
            data.sharedStreaks = [s]
            for day in 1...7 {
                for (who, habit) in [(AppData.meID, read.id), (mia.memberID, mia.habitID)] {
                    data.results.append(DayResult(memberID: who, habitID: habit, day: self.d(day), status: .done, updatedAt: now, timeZoneID: self.la.identifier))
                }
            }
        }
        m.settleSharedLedgers()
        let before = m.sharedStatus(try XCTUnwrap(m.sharedStreak(s.id)))
        XCTAssertGreaterThanOrEqual(before.best, 6, "the finished days together (the 7th is still open)")
        let ledgerBefore = m.sharedStreak(s.id)?.ledger

        XCTAssertTrue(m.changeMyHabit(s.id, to: read2.id))
        let after = try XCTUnwrap(m.sharedStreak(s.id))
        XCTAssertEqual(m.mySharedMember(after)?.habitID, read2.id, "the group counts Read 2 now")
        XCTAssertEqual(m.sharedStatus(after).best, before.best, "days already counted for the group stay")
        XCTAssertEqual(Array((after.ledger).prefix(ledgerBefore?.count ?? 0)), ledgerBefore ?? [], "finished periods unchanged")
        XCTAssertEqual(m.current(habit: read2.id), 0, "my streak for the group follows Read 2")
        XCTAssertNotNil(m.habit(read.id), "the old habit is kept")
        XCTAssertEqual(m.data.results.filter { $0.habitID == read.id }.count, 7, "its days are kept")
        XCTAssertTrue(m.sharedStreaks(linkedTo: read.id).isEmpty, "Read is personal now")
    }

    /// The rule: same schedule only, not a limit habit, not the one already linked; a new habit is made from the goal.
    @MainActor func testOnlyACompatibleHabitAndANewOne() throws {
        let read = Habit(name: "Read", emoji: "📖")
        let gym = Habit(name: "Gym", emoji: "🏋", schedule: .timesPerPeriod(.week, 3))
        let m = model(now: d(10).start(in: la).addingTimeInterval(12 * 3600), habits: [read, gym])
        let s = try XCTUnwrap(m.createSharedStreak(habit: read.id, startDay: d(10)))
        XCTAssertEqual(m.changeHabitProblem(s, to: read.id), tr("Counts for this group now."))
        XCTAssertEqual(m.changeHabitProblem(s, to: gym.id), tr("This habit has a different schedule. Make a new habit for this group."))
        XCTAssertFalse(m.changeMyHabit(s.id, to: gym.id), "refused")
        let new = try XCTUnwrap(m.changeMyHabitToNew(s.id))
        XCTAssertEqual(m.habit(new)?.name, s.goal.name)
        XCTAssertEqual(m.mySharedMember(try XCTUnwrap(m.sharedStreak(s.id)))?.habitID, new)
        XCTAssertNotNil(m.habit(read.id), "Read stays")
    }

    /// Mid-day: Read done today, Read 2 not: the confirm says so (today counts only once Read 2 is done).
    @MainActor func testTheConfirmTextSaysWhatHappens() throws {
        let read = Habit(name: "Read", emoji: "📖"), read2 = Habit(name: "Read 2", emoji: "📕")
        let m = model(now: d(10).start(in: la).addingTimeInterval(12 * 3600), habits: [read, read2])
        let s = try XCTUnwrap(m.createSharedStreak(habit: read.id, startDay: d(10)))
        m.toggleToday(habit: read.id)
        let text = m.changeHabitMessage(s, to: "Read 2", newDoneToday: false)
        XCTAssertTrue(text.hasPrefix(tr("Your streak for this group will follow \("Read 2"). Past days already counted for the group stay.")))
        XCTAssertTrue(text.contains("Read 2"))
        XCTAssertEqual(m.changeHabitMessage(s, to: "Read 2", newDoneToday: true),
                       tr("Your streak for this group will follow \("Read 2"). Past days already counted for the group stay."))
    }
}
