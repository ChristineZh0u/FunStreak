import XCTest
@testable import FunStreak

/// Pure streak-save rules.
final class StreakSavesPureTests: XCTestCase {
    private func d(_ day: Int, _ m: Int = 3) -> LocalDay { LocalDay(year: 2026, month: m, day: day) }

    func testMilestones() {
        XCTAssertEqual(StreakSaves.milestones(upTo: 6), [])
        XCTAssertEqual(StreakSaves.milestones(upTo: 7), [7])
        XCTAssertEqual(StreakSaves.milestones(upTo: 20), [7, 14])
        XCTAssertEqual(StreakSaves.milestones(upTo: 21), [7, 14, 21])
    }

    func testGrantCapsAtThreeAndTakeBackFloorsAtZero() {
        XCTAssertEqual(StreakSaves.grant(balance: 2, count: 2), 3)
        XCTAssertEqual(StreakSaves.takeBack(balance: 0, count: 1), 0)   // a spent save is not clawed back
    }

    func testLostStreakKeepsTheSave() {
        // Earned 7 in a run starting the 1st; the streak is now lost (no run): nothing changes.
        let s = StreakSaves.step(milestones: [7], runStart: d(1), balance: 1, streak: 0, currentRunStart: nil, isUndo: false)
        XCTAssertEqual(s.balance, 1)
        XCTAssertEqual(s.milestones, [7])
    }

    func testRunKeptBySaveDoesNotEarnTwice() {
        // A save bridged the gap, so the run still starts on the 1st: the 7 is not earned again.
        let s = StreakSaves.step(milestones: [7], runStart: d(1), balance: 0, streak: 8, currentRunStart: d(1), isUndo: false)
        XCTAssertEqual(s.balance, 0)
        XCTAssertEqual(s.earned, 0)
    }

    func testNewRunCanEarnAgain() {
        // The old run was lost; a new run from the 20th reaches 7: earns again.
        let s = StreakSaves.step(milestones: [7], runStart: d(1), balance: 0, streak: 7, currentRunStart: d(20), isUndo: false)
        XCTAssertEqual(s.balance, 1)
        XCTAssertEqual(s.milestones, [7])
        XCTAssertEqual(s.runStart, d(20))
    }

    func testNewlyEarned() {
        XCTAssertEqual(StreakSaves.newlyEarned(before: [7], after: [7, 14]), [14])
        XCTAssertEqual(StreakSaves.newlyEarned(before: [7, 14], after: [7]), [])   // an undo earns nothing
    }

    func testSaveCoversAWholeMissedPeriod() {
        // 2x/week, Sunday-first. Week Mar 1-7 met (1, 2). Week 8-14: nothing done, but saved on the 14th.
        // Today is Mon 16 (this week not met yet): the run is 2 weeks, the saved week counting as met.
        let n = ScheduleStreak.periods(.week, target: 2, success: [d(1), d(2)], today: d(16), firstWeekday: 1,
                                       firstDay: d(1), saved: [d(14)])
        XCTAssertEqual(n, 2)
        // Without the save the missed week breaks the run.
        XCTAssertEqual(ScheduleStreak.periods(.week, target: 2, success: [d(1), d(2)], today: d(16), firstWeekday: 1,
                                              firstDay: d(1)), 0)
    }

    func testPlanCoversWholeGapOrNothing() {
        XCTAssertEqual(StreakSaves.plan(missedDueDays: [d(10), d(9)], available: 2)?.days, [d(9), d(10)])
        XCTAssertNil(StreakSaves.plan(missedDueDays: [d(9), d(10)], available: 1))   // partial gap: refused
        XCTAssertNil(StreakSaves.plan(missedDueDays: [], available: 3))
    }
}

/// Streak saves as the model runs them.
final class StreakSavesModelTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Los_Angeles")!
    private var clock = Date()
    private func date(_ d: Int, _ h: Int = 12, _ month: Int = 3) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        return c.date(from: DateComponents(year: 2026, month: month, day: d, hour: h))!
    }
    private func local(_ d: Int, _ m: Int = 3) -> LocalDay { LocalDay(year: 2026, month: m, day: d) }
    private func makeModel() -> AppModel {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        return AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: c),
                        nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.clock })
    }
    /// Check in on the given day-of-March for the owner.
    private func checkIn(_ model: AppModel, _ h: UUID, days: [Int]) {
        for day in days { clock = date(day); model.toggleToday(habit: h) }
    }

    func testEarnsAtSevenFourteenTwentyOne() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, h.id, days: Array(1...7))      // 7-day streak
        XCTAssertEqual(model.savesAvailable, 1)
        checkIn(model, h.id, days: Array(8...14))     // 14
        XCTAssertEqual(model.savesAvailable, 2)
        checkIn(model, h.id, days: Array(15...21))    // 21
        XCTAssertEqual(model.savesAvailable, 3)
        checkIn(model, h.id, days: Array(22...28))    // 28 -> still capped at 3
        XCTAssertEqual(model.savesAvailable, 3)
    }

    func testUndoTakesTheSaveBack() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, h.id, days: Array(1...7))
        XCTAssertEqual(model.savesAvailable, 1)
        clock = date(7); model.toggleToday(habit: h.id)   // undo day 7 -> streak 6, below the milestone
        XCTAssertEqual(model.savesAvailable, 0)
    }

    func testSpendOneSaveKeepsTheStreak() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, h.id, days: Array(1...7))           // streak 7, 1 save
        clock = date(9)                                    // today is the 9th; the 8th was missed
        model.refresh()                                    // the app opens after the miss: the save must survive
        XCTAssertEqual(model.savesAvailable, 1)
        XCTAssertTrue(model.useStreakSaves(habit: h.id, missedDays: [local(8)]))
        XCTAssertEqual(model.savesAvailable, 0)
        clock = date(9); model.toggleToday(habit: h.id)    // do today
        XCTAssertEqual(model.current(habit: h.id), 8)      // 1..7 + (saved 8) + 9 = 8 due occurrences
    }

    func testSpendSeveralForAMultiDayGap() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, h.id, days: Array(1...14))          // 2 saves
        clock = date(17)                                   // 15 and 16 missed
        XCTAssertTrue(model.useStreakSaves(habit: h.id, missedDays: [local(15), local(16)]))
        XCTAssertEqual(model.savesAvailable, 0)
    }

    func testRefusesPartialGap() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, h.id, days: Array(1...7))           // only 1 save
        clock = date(10)                                   // 8 and 9 missed -> need 2
        XCTAssertFalse(model.useStreakSaves(habit: h.id, missedDays: [local(8), local(9)]))
        XCTAssertEqual(model.savesAvailable, 1)            // nothing spent
    }

    func testMigrationStartsAtZeroNoBackfill() {
        // A pre-feature file: a 30-day streak already on disk, but no earned saves.
        let repo = InMemoryRepository()
        let h = Habit(name: "Run", emoji: "🏃")
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        let today = LocalDay(date(31), in: tz)
        let results = (1...30).map { DayResult(memberID: AppData.meID, habitID: h.id, day: today.adding(-$0),
                                               status: .done, updatedAt: date(31), timeZoneID: tz.identifier) }
        try? repo.save(AppData(habits: [h], groups: [], results: results))
        clock = date(31)
        let model = AppModel(repository: repo, calculator: StreakCalculator(calendar: c),
                             nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.clock })
        // The 30-day streak from before the feature earns nothing: the pool starts at 0 (no backfill).
        XCTAssertEqual(model.savesAvailable, 0)
        XCTAssertTrue(model.data.savesInitialized)
        // But the NEXT multiple of 7 in the same run (35) earns one.
        for day in 31...35 { clock = date(day); model.toggleToday(habit: h.id) }
        XCTAssertEqual(model.savesAvailable, 1)
    }

    func testNotAllowedForFinalGroupDay() {
        // A day already final in a group cannot be saved.
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, h.id, days: Array(1...7))
        let g = model.addGroup(name: "Fam", habitIDs: [h.id], demoMembers: [])
        model.commit { d in
            if let i = d.groups.firstIndex(where: { $0.id == g.id }) {
                d.groups[i].remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner,
                                                 myZone: ZoneRef(name: "z", owner: "me"), myShareURL: "u")
            }
        }
        // Far in the future so the 8th is long past its 36h final time.
        clock = date(20)
        XCTAssertFalse(model.canUseSaveForDay(habit: h.id, day: local(8)))
    }

    func testNotAllowedForNonDueDay() {
        clock = date(2)
        let model = makeModel()
        var h = model.addHabit(name: "Run", emoji: "🏃")
        h.schedule = .weekdays([2, 4, 6])   // Mon/Wed/Fri; Sat the 14th is not due
        model.updateHabit(h)
        clock = date(15)
        XCTAssertFalse(model.canUseSaveForDay(habit: h.id, day: local(14)))
    }

    func testForgedSavedRecordFromAnotherMemberIsRejected() {
        let payload = SharedCodec.encode(ResultPayload(habitID: UUID(), day: local(8), status: .failed,
                                                       updatedAt: date(8), timeZoneID: tz.identifier, settled: true, saved: true))
        let bobZone = ZoneRef(name: "m-bob", owner: "bob")
        // A genuine record: bob's own saved day in bob's zone.
        let genuine = BackendRecord(zone: bobZone, name: "res", kind: Kind.result, payload: payload,
                                    creator: "bob", lastModifiedBy: "bob", modifiedAt: date(8))
        XCTAssertTrue(JoinDecisionRules.honorsResult(record: genuine, owner: "bob"))
        // Forged: eve wrote a "saved" record (or it claims to be bob's but eve authored it).
        let forged = BackendRecord(zone: bobZone, name: "res", kind: Kind.result, payload: payload,
                                   creator: "eve", lastModifiedBy: "eve", modifiedAt: date(8))
        XCTAssertFalse(JoinDecisionRules.honorsResult(record: forged, owner: "bob"))
    }

    func testSavedDayMakesMemberNotCountedInGroup() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, h.id, days: Array(1...7))            // 1 save
        let g = model.addGroup(name: "Fam", habitIDs: [h.id], demoMembers: [])
        clock = date(9)
        XCTAssertTrue(model.useStreakSaves(habit: h.id, missedDays: [local(8)]))
        // On the saved day (the 8th) I am not counted for the group (the flame does not break for me).
        let index = GroupStreakRules.index(model.effectiveResults)
        let me = model.group(g.id)!.members.first(where: \.isMe)!
        XCTAssertFalse(model.rules.isCounted(me, in: model.group(g.id)!, day: local(8), results: index))
    }
}
