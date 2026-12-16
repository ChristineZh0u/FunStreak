import XCTest
@testable import FunStreak

/// Shared streaks M2b: creating one from a habit on this phone, the editor switch, and old files.
@MainActor
final class SharedStreakModelTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c
    }

    private func model(_ data: AppData = AppData()) -> AppModel {
        let repo = InMemoryRepository()
        try? repo.save(data)
        return AppModel(repository: repo, calculator: StreakCalculator(calendar: calendar), nightStore: InMemoryNightStore(),
                        screenTime: NoScreenTime(), now: { self.now }, backend: nil)
    }

    /// A "Read" habit done on each of the 37 days before today.
    private func readerWith37Days() -> (AppModel, Habit) {
        let read = Habit(name: "Read", emoji: "📖")
        let today = LocalDay(now, in: calendar.timeZone)
        let results = (1...37).map { DayResult(memberID: AppData.meID, habitID: read.id, day: today.adding(-$0), status: .done,
                                               updatedAt: now, timeZoneID: calendar.timeZone.identifier) }
        return (model(AppData(habits: [read], groups: [], results: results)), read)
    }

    /// "Invite people" never does nothing: no iCloud gives the sign-in message; a failed share gives an error.
    func testInviteWithoutICloudOrWithAFailedShareSaysWhy() async throws {
        let (m, read) = readerWith37Days()
        let s = try XCTUnwrap(m.createSharedStreak(habit: read.id, startDay: m.todayKey))
        guard case .problem(let p) = await m.startInvite(sharedStreak: s.id) else { return XCTFail("no message") }
        XCTAssertEqual(p.message, SharingTexts.inviteNeedsICloud)
        XCTAssertNil(p.details, "nothing to copy: iCloud is just not signed in")

        // iCloud is there but the public save fails (iCloud says no): an error is shown, not nothing.
        let db = InMemoryPublicDB(now: { self.now })
        let repo = InMemoryRepository()
        try repo.save(m.data)
        let online = AppModel(repository: repo, calculator: StreakCalculator(calendar: calendar), nightStore: InMemoryNightStore(),
                              screenTime: NoScreenTime(), now: { self.now }, backend: nil, publicStore: db.store(for: "_me"),
                              keyStore: InMemoryKeyStore())
        await online.refreshCloudStatus()
        XCTAssertTrue(online.canShare)
        db.failNext = .quota
        guard case .problem(let failed) = await online.startInvite(sharedStreak: s.id) else { return XCTFail("no message") }
        XCTAssertFalse(failed.message.isEmpty)
        XCTAssertNotEqual(failed.message, SharingTexts.inviteNeedsICloud)
        XCTAssertTrue(failed.details?.contains("step: public save") == true, "names the step: \(failed.details ?? "")")
    }

    func testCreatingFromAHabitWithALongStreakStartsTogetherAtZero() throws {
        let (m, read) = readerWith37Days()
        XCTAssertEqual(m.current(habit: read.id), 37)
        let bestBefore = m.best(habit: read.id)
        let s = try XCTUnwrap(m.createSharedStreak(habit: read.id, startDay: m.todayKey))
        XCTAssertEqual(s.goal.name, "Read")
        XCTAssertEqual(s.goal.schedule, .daily)
        XCTAssertEqual(s.members.map(\.habitID), [read.id], "my existing habit is linked")
        let st = m.sharedStatus(s)
        XCTAssertEqual(st.current, 0)
        XCTAssertEqual(st.state, .waiting(needed: 1), "alone: waiting for others")
        // Checking in today grows my personal streak only.
        m.toggleToday(habit: read.id)
        XCTAssertEqual(m.current(habit: read.id), 38)
        XCTAssertEqual(m.sharedStatus(m.sharedStreak(s.id)!).current, 0)
        XCTAssertGreaterThanOrEqual(m.best(habit: read.id), bestBefore)
    }

    func testOnlySupportedHabitsCanBeShared() {
        let m = model()
        let sleep = m.addHabit(name: "Sleep", emoji: "😴", sleep: SleepSettings())
        XCTAssertNotNil(m.createSharedStreak(habit: sleep.id, startDay: m.todayKey), "sleep habits can be shared")
        let limit = Habit(name: "Less phone", emoji: "📱", screenLimit: ScreenLimitSettings())
        m.upsertHabit(limit)
        XCTAssertNil(m.createSharedStreak(habit: limit.id, startDay: m.todayKey), "a Screen Time limit habit stays personal")
        XCTAssertFalse(m.canInviteFriends(habit: limit.id))
        let monthly = Habit(name: "Hike", emoji: "🥾", schedule: .timesPerPeriod(.month, 2))
        m.upsertHabit(monthly)
        XCTAssertNil(m.createSharedStreak(habit: monthly.id, startDay: m.todayKey), "month goals are not offered in v1")
        let weekly = Habit(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3))
        m.upsertHabit(weekly)
        XCTAssertNotNil(m.createSharedStreak(habit: weekly.id, startDay: m.todayKey))
        XCTAssertNil(m.createSharedStreak(habit: weekly.id, startDay: m.todayKey), "one shared streak per habit")
    }

    func testTheEditorSwitchCreatesALinkedSharedStreak() {
        let m = model()
        let draft = HabitEditorState(habit: nil)
        draft.name = "Gym Together"
        draft.emoji = "🏋️"
        draft.schedule = .timesPerPeriod(.week, 3)
        draft.sharedOn = true
        XCTAssertTrue(draft.canShare)
        XCTAssertTrue(draft.save(into: m))
        XCTAssertEqual(m.data.sharedStreaks.count, 1)
        XCTAssertEqual(m.data.sharedStreaks.first?.members.first?.habitID, draft.habitID)
        // A second Save does not make another one.
        XCTAssertTrue(draft.save(into: m))
        XCTAssertEqual(m.data.sharedStreaks.count, 1)
        // A sleep draft can share; a Screen Time limit draft cannot.
        let sleepy = HabitEditorState(habit: nil)
        sleepy.sleepOn = true
        XCTAssertTrue(sleepy.canShare)
        let limited = HabitEditorState(habit: nil)
        limited.limitOn = true
        XCTAssertFalse(limited.canShare)
    }

    /// docs/SLEEP_SHARED_PLAN.md: a linked habit can turn sleep on with its own bedtime, but cannot become a limit habit or
    /// change its schedule.
    func testALinkedHabitCanBecomeASleepHabitButNotALimitOrAnotherSchedule() {
        let m = model()
        let read = m.addHabit(name: "Bed by 11", emoji: "😴")
        XCTAssertNotNil(m.createSharedStreak(habit: read.id, startDay: m.todayKey))
        let draft = HabitEditorState(habit: m.habit(read.id))
        draft.sleepOn = true
        draft.sleep = SleepSettings(bedtimeMinutes: 22 * 60 + 30, wakeMinutes: 6 * 60, thresholdMinutes: 10)
        XCTAssertTrue(draft.save(into: m), "no Screen Time access and no apps chosen: the editor still closes")
        XCTAssertEqual(m.habit(read.id)?.sleep?.bedtimeMinutes, 22 * 60 + 30, "my own bedtime")
        // Build 137 bug: editing the bedtime of a shared sleep habit again must save and close too.
        let again = HabitEditorState(habit: m.habit(read.id))
        again.sleep.bedtimeMinutes = 23 * 60
        again.sleep.wakeMinutes = 7 * 60 + 15
        XCTAssertTrue(again.save(into: m))
        XCTAssertEqual(m.habit(read.id)?.sleep?.bedtimeMinutes, 23 * 60)
        XCTAssertEqual(m.habit(read.id)?.sleep?.wakeMinutes, 7 * 60 + 15)
        // A link whose schedule never matched exactly (an older join) does not lock the bedtime either.
        m.commit { d in
            if let i = d.sharedStreaks.firstIndex(where: { $0.members.contains { $0.habitID == read.id } }) {
                d.sharedStreaks[i].goal.schedule = .weekdays([2, 3, 4, 5, 6])
            }
        }
        let odd = HabitEditorState(habit: m.habit(read.id))
        odd.sleep.bedtimeMinutes = 22 * 60
        XCTAssertTrue(odd.save(into: m))
        XCTAssertEqual(m.habit(read.id)?.sleep?.bedtimeMinutes, 22 * 60)
        XCTAssertNotNil(m.sharedStreak(linkedTo: read.id), "still linked")
        let limit = HabitEditorState(habit: m.habit(read.id))
        limit.limitOn = true
        XCTAssertFalse(limit.save(into: m))
        XCTAssertNil(m.habit(read.id)?.screenLimit)
        let weekly = HabitEditorState(habit: m.habit(read.id))
        weekly.schedule = .timesPerPeriod(.week, 3)
        XCTAssertFalse(weekly.save(into: m))
        XCTAssertEqual(m.habit(read.id)?.schedule, .daily)
    }

    /// Turning sleep on for an old habit never re-judges its old check-ins.
    func testTurningSleepOnKeepsOldDaysAsTheyWere() {
        let m = model()
        let h = m.addHabit(name: "Read", emoji: "📖")
        let old = m.todayKey.adding(-3)
        m.commit { $0.results.append(DayResult(memberID: AppData.meID, habitID: h.id, day: old, status: .done, updatedAt: Date(),
                                               timeZoneID: TimeZone.current.identifier)) }
        let draft = HabitEditorState(habit: m.habit(h.id))
        draft.sleepOn = true
        _ = draft.save(into: m)
        m.refresh()
        let r = m.data.results.first { $0.habitID == h.id && $0.day == old }
        XCTAssertEqual(r?.status, .done)
        XCTAssertEqual(r?.settled, false)
        XCTAssertTrue(m.successDays(habit: h.id).contains(old), "the old check-in still counts")
    }

    func testAnOldFileWithoutSharedStreaksLoads() throws {
        var data = AppData(habits: [Habit(name: "Read", emoji: "📖")], groups: [], results: [])
        data.sharedStreaks = []
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(data)) as! [String: Any]
        json.removeValue(forKey: "sharedStreaks")
        let decoded = try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.habits.count, 1)
        XCTAssertTrue(decoded.sharedStreaks.isEmpty)
        // One broken entry does not lose the others.
        let m = model()
        let h = m.addHabit(name: "Run", emoji: "🏃")
        m.createSharedStreak(habit: h.id, startDay: m.todayKey)
        var full = try JSONSerialization.jsonObject(with: JSONEncoder().encode(m.data)) as! [String: Any]
        var list = full["sharedStreaks"] as! [Any]
        list.append(["id": "not-a-streak"])
        full["sharedStreaks"] = list
        XCTAssertEqual(try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: full)).sharedStreaks.count, 1)
    }

    func testMyCheckInThatCompletesTheDayShowsTheMomentAndAnUndoTakesItBack() throws {
        let m = model()
        let read = m.addHabit(name: "Read", emoji: "📖")
        let s = try XCTUnwrap(m.createSharedStreak(habit: read.id, startDay: m.todayKey))
        let today = m.todayKey
        let sam = SharedStreakMember(memberID: UUID(), userID: "sam", name: "Sam", habitID: UUID(), joinDay: today.adding(-5),
                                     timeZoneID: calendar.timeZone.identifier, heartbeatDays: Set((0...5).map { today.adding(-$0) }))
        m.commit { d in
            d.sharedStreaks[0].members.append(sam)
            d.results.append(DayResult(memberID: sam.memberID, habitID: sam.habitID, day: today, status: .done, updatedAt: self.now,
                                       timeZoneID: self.calendar.timeZone.identifier))
        }
        m.toggleToday(habit: read.id)
        let moment = try XCTUnwrap(m.sharedCompletion)
        XCTAssertEqual(moment.streakID, s.id)
        XCTAssertEqual(moment.count, 1, "Day 1 Together")
        XCTAssertTrue(moment.newBest)
        m.toggleToday(habit: read.id)
        XCTAssertNil(m.sharedCompletion, "an undo takes it back")
        m.deleteSharedStreak(s.id)
        XCTAssertTrue(m.data.sharedStreaks.isEmpty)
        XCTAssertNotNil(m.habit(read.id), "my habit stays")
    }
}
