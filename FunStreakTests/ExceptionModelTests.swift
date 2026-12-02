import XCTest
@testable import FunStreak

/// The missed-day prompt and exceptions as the model runs them, on local data.
final class ExceptionModelTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Los_Angeles")!
    private var clock = Date()

    private func date(_ d: Int, _ h: Int = 12, _ month: Int = 3) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c.date(from: DateComponents(year: 2026, month: month, day: d, hour: h))!
    }
    private func local(_ d: Int, _ month: Int = 3) -> LocalDay { LocalDay(year: 2026, month: month, day: d) }

    private func makeModel() -> AppModel {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: c),
                        nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.clock })
    }

    /// Checks in on the given days for the owner.
    private func checkIn(_ model: AppModel, habit: UUID, on days: [Int]) {
        for day in days { clock = date(day); model.toggleToday(habit: habit) }
    }

    func testMissedYesterdayIsPrompted() {
        clock = date(8)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, habit: h.id, on: [8, 9, 10])
        clock = date(12)                     // today is the 12th, so the 11th was missed
        let rows = model.missedPrompts()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.lostStreak, 3)
        XCTAssertFalse(rows.first!.lockedInGroup)
    }

    func testAskedOnceThenSilent() {
        clock = date(8)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, habit: h.id, on: [8, 9, 10])
        clock = date(12)
        model.recordMissedDayLoss(habit: h.id)
        XCTAssertTrue(model.missedPrompts().isEmpty)     // never asked twice
    }

    func testBackfillOnlyTheImmediatePreviousDay() {
        clock = date(8)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, habit: h.id, on: [8, 9, 10])
        clock = date(12)
        XCTAssertTrue(model.backfillMissedDay(habit: h.id))
        // The 11th is now a late success, so the streak counts through it.
        XCTAssertTrue(model.successDays(habit: h.id).contains(local(11)))
    }

    func testPersonalExceptionKeepsTheStreak() {
        clock = date(8)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, habit: h.id, on: [8, 9, 10])
        clock = date(12)
        // Excuse the 11th: the streak is not broken by the gap.
        let result = model.requestException(habit: h.id, day: local(11), reason: .sick, note: "", shareNote: false)
        XCTAssertEqual(result, .granted)
        // Check in today (12th): current streak counts 8,9,10,(excused 11),12.
        clock = date(12); model.toggleToday(habit: h.id)
        XCTAssertEqual(model.current(habit: h.id), 4)
    }

    func testExcusedDayIsNeverAskedAgain() {
        clock = date(8)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        checkIn(model, habit: h.id, on: [8, 9, 10])
        clock = date(12)
        _ = model.requestException(habit: h.id, day: local(11), reason: .sick, note: "", shareNote: false)
        XCTAssertTrue(model.missedPrompts().isEmpty)
    }

    func testPersonalCapBlocksBeyond14() {
        clock = date(1, 12, 3)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        // A 14-day break fills the cap.
        clock = date(1)
        XCTAssertEqual(model.planBreak(habit: h.id, start: local(2), end: local(15), reason: .vacation), .granted)
        // One more day is over the cap.
        let more = model.planBreak(habit: h.id, start: local(16), end: local(16), reason: .vacation)
        if case .denied = more {} else { XCTFail("expected denied, got \(more)") }
    }

    func testNoteIsClippedTo80() {
        clock = date(10)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        let long = String(repeating: "x", count: 200)
        _ = model.planBreak(habit: h.id, start: local(11), end: local(11), reason: .other, note: long)
        XCTAssertLessThanOrEqual(model.data.exceptions.first?.note.count ?? 999, 80)
    }

    func testGroupExceptionIsAutoApprovedWhenSolo() {
        clock = date(8)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        let g = model.addGroup(name: "Fam", habitIDs: [h.id], demoMembers: [])  // only me, local group
        // Local groups aren't shared, so this is still a personal grant; make it a shared group via remote stub.
        model.commit { d in
            if let i = d.groups.firstIndex(where: { $0.id == g.id }) {
                d.groups[i].remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner,
                                                 myZone: ZoneRef(name: "z", owner: "me"), myShareURL: "u")
            }
        }
        clock = date(12)
        let result = model.requestException(habit: h.id, day: local(11), reason: .sick, note: "", shareNote: false)
        XCTAssertEqual(result, .autoApproved)   // solo real member auto-approves
        XCTAssertEqual(model.data.exceptions.first?.state, .approved)
    }

    func testExpiredPendingExceptionBecomesDeclined() {
        clock = date(10)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        model.commit { d in
            d.exceptions.append(StreakException(habitID: h.id, startDay: self.local(9), endDay: self.local(9),
                                                reason: .sick, state: .pending, requestedAt: self.date(10),
                                                timeZoneID: self.tz.identifier))
        }
        // Long after the day's final time (36h past end of the 9th).
        clock = date(15)
        model.settleExpiredExceptions()
        XCTAssertEqual(model.data.exceptions.first?.state, .declined)
    }
}
