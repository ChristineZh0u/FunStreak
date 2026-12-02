import XCTest
@testable import FunStreak

/// Pure allowance and break-editing rules.
final class BreakRulesTests: XCTestCase {
    private let h = UUID()
    private func d(_ day: Int, _ m: Int = 3) -> LocalDay { LocalDay(year: 2026, month: m, day: day) }
    private func brk(_ s: LocalDay, _ e: LocalDay, state: ExceptionState = .approved) -> StreakException {
        StreakException(habitID: h, startDay: s, endDay: e, reason: .vacation, state: state, requestedAt: .now, timeZoneID: "UTC")
    }

    // MARK: Allowance and refill date

    func testNoneUsed() {
        let a = ExceptionRules.allowance([], habit: h, today: d(10))
        XCTAssertEqual(a, .init(used: 0, left: 14, nextRefill: nil, refillCount: 0))
    }

    func testOneUsedComesBackNinetyDaysLater() {
        let a = ExceptionRules.allowance([brk(d(5), d(5))], habit: h, today: d(10))
        XCTAssertEqual(a.used, 1)
        XCTAssertEqual(a.left, 13)
        XCTAssertEqual(a.nextRefill, d(5).adding(90))
        XCTAssertEqual(a.refillCount, 1)
    }

    func testSeveralDaysComeBackOneAtATimeOldestFirst() {
        // A 3-day break: the days come back on three different dates, the oldest first.
        let a = ExceptionRules.allowance([brk(d(5), d(7))], habit: h, today: d(10))
        XCTAssertEqual(a.used, 3)
        XCTAssertEqual(a.nextRefill, d(5).adding(90))
        XCTAssertEqual(a.refillCount, 1)
    }

    func testWindowEdge() {
        let today = d(10)
        // A day exactly 90 days ago has already come back; 89 days ago still counts and comes back tomorrow.
        let gone = ExceptionRules.allowance([brk(today.adding(-90), today.adding(-90))], habit: h, today: today)
        XCTAssertEqual(gone.used, 0)
        let edge = ExceptionRules.allowance([brk(today.adding(-89), today.adding(-89))], habit: h, today: today)
        XCTAssertEqual(edge.used, 1)
        XCTAssertEqual(edge.nextRefill, today.adding(1))
    }

    func testRefillDateAcrossDST() {
        // US DST starts 2026-03-08; date maths is on calendar days, so +90 lands on the right date.
        let a = ExceptionRules.allowance([brk(d(1), d(1))], habit: h, today: d(10))
        XCTAssertEqual(a.nextRefill, LocalDay(year: 2026, month: 5, day: 30))
    }

    func testPendingDaysDoNotCount() {
        XCTAssertEqual(ExceptionRules.allowance([brk(d(12), d(14), state: .pending)], habit: h, today: d(10)).used, 0)
    }

    // MARK: Edit and cancel

    func testShorten() throws {
        let b = brk(d(12), d(16))
        let c = try ExceptionRules.editBreak(b, newStart: d(12), newEnd: d(13), today: d(10), exceptions: [b]).get()
        XCTAssertEqual(c.removed, [d(14), d(15), d(16)])
        XCTAssertTrue(c.added.isEmpty)
    }

    func testExtendWithinAllowance() throws {
        let b = brk(d(12), d(13))
        let c = try ExceptionRules.editBreak(b, newStart: d(12), newEnd: d(20), today: d(10), exceptions: [b]).get()
        XCTAssertEqual(c.added.count, 7)
    }

    func testExtendOverAllowanceRefused() {
        let used = brk(d(1), d(10))                 // 10 days already used
        let b = brk(d(12), d(13))                   // 2 more = 12
        XCTAssertEqual(ExceptionRules.editBreak(b, newStart: d(12), newEnd: d(16), today: d(11), exceptions: [used, b]),
                       .failure(.overCap))          // 10 + 5 = 15 > 14
    }

    func testMoveAFutureBreak() throws {
        let b = brk(d(12), d(14))
        let c = try ExceptionRules.editBreak(b, newStart: d(20), newEnd: d(22), today: d(10), exceptions: [b]).get()
        XCTAssertEqual(c.start, d(20))
        XCTAssertEqual(c.removed, [d(12), d(13), d(14)])
    }

    func testStartedBreakPastDaysLocked() throws {
        let b = brk(d(8), d(12))                    // started on the 8th; today is the 10th
        XCTAssertEqual(ExceptionRules.editBreak(b, newStart: d(9), newEnd: d(12), today: d(10), exceptions: [b]),
                       .failure(.pastDaysLocked))   // can't move past days
        XCTAssertEqual(ExceptionRules.editBreak(b, newStart: d(8), newEnd: d(9), today: d(10), exceptions: [b]),
                       .failure(.pastDaysLocked))   // can't free past days by editing
        let longer = try ExceptionRules.editBreak(b, newStart: d(8), newEnd: d(14), today: d(10), exceptions: [b]).get()
        XCTAssertEqual(longer.added, [d(13), d(14)])
    }

    func testCancelFutureRemovesAll() throws {
        let c = try ExceptionRules.cancelBreak(brk(d(12), d(14)), today: d(10)).get()
        XCTAssertNil(c.start)
        XCTAssertEqual(c.removed.count, 3)
    }

    func testCancelStartedEndsYesterday() throws {
        let c = try ExceptionRules.cancelBreak(brk(d(8), d(12)), today: d(10)).get()
        XCTAssertEqual(c.start, d(8))
        XCTAssertEqual(c.end, d(9))
        XCTAssertEqual(c.removed, [d(10), d(11), d(12)])   // today and later freed; 8 and 9 stay
    }

    func testOverlapRefused() {
        let a = brk(d(12), d(14)), b = brk(d(20), d(22))
        XCTAssertEqual(ExceptionRules.editBreak(b, newStart: d(14), newEnd: d(22), today: d(10), exceptions: [a, b]),
                       .failure(.overlap))
        XCTAssertEqual(ExceptionRules.validateBreak(start: d(13), end: d(15), today: d(10), exceptions: [a], habit: h), .overlap)
    }

    func testFinalDayInGroupLocked() {
        let b = brk(d(10), d(14))
        XCTAssertEqual(ExceptionRules.editBreak(b, newStart: d(10), newEnd: d(12), today: d(10), exceptions: [b], lockedDays: [d(13)]),
                       .failure(.finalInGroup))
        XCTAssertEqual(ExceptionRules.cancelBreak(b, today: d(10), lockedDays: [d(10)]), .failure(.finalInGroup))
    }

    // MARK: Imported payloads

    func testPeerPayloadValidated() {
        let base = ExceptionPayload(id: UUID(), habitID: h, startDay: d(12), endDay: d(14), reason: "sick", state: "approved", note: nil)
        XCTAssertNotNil(base.validated(owner: UUID(), joinDay: d(1), today: d(10), now: .now))
        var bad = base; bad.reason = "party"
        XCTAssertNil(bad.validated(owner: UUID(), joinDay: d(1), today: d(10), now: .now))     // unknown reason
        var long = base; long.endDay = d(30)
        XCTAssertNil(long.validated(owner: UUID(), joinDay: d(1), today: d(10), now: .now))    // longer than 14 days
        var noted = base; noted.note = String(repeating: "x", count: 500)
        XCTAssertEqual(noted.validated(owner: UUID(), joinDay: d(1), today: d(10), now: .now)?.note.count, 80)
    }
}

/// Breaks as the model runs them, and the "breaks never count toward the streak" check.
final class BreakModelTests: XCTestCase {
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

    func testAllowanceRefundAfterCancel() {
        clock = date(10)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        XCTAssertEqual(model.planBreak(habit: h.id, start: local(12), end: local(16)), .granted)
        XCTAssertEqual(model.allowance(h.id).used, 5)
        let id = model.upcomingBreaks(h.id)[0].id
        XCTAssertEqual(model.cancelBreak(id), .granted)
        XCTAssertEqual(model.allowance(h.id).used, 0)              // the never-spent days come back at once
        XCTAssertTrue(model.upcomingBreaks(h.id).isEmpty)
    }

    private func sharedTwoPersonHabit(_ model: AppModel) -> Habit {
        let h = model.addHabit(name: "Run", emoji: "🏃")
        let g = model.addGroup(name: "Fam", habitIDs: [h.id], demoMembers: [])
        model.commit { d in
            guard let i = d.groups.firstIndex(where: { $0.id == g.id }) else { return }
            d.groups[i].remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner,
                                             myZone: ZoneRef(name: "z", owner: "me"), myShareURL: "u")
            d.groups[i].members.append(Membership(memberID: UUID(), name: "B", joinedAt: .now, joinDay: local(1),
                                                  timeZoneID: self.tz.identifier))
        }
        return h
    }

    func testGroupExtendMakesANewRequestOnlyForAddedDays() {
        clock = date(10)
        let model = makeModel()
        let h = sharedTwoPersonHabit(model)
        XCTAssertEqual(model.planBreak(habit: h.id, start: local(12), end: local(13)), .requested)
        // The group approves it.
        let id = model.upcomingBreaks(h.id)[0].id
        model.answerException(id, approve: true)
        // Extending asks again only for the new days; the approved days stay approved.
        XCTAssertEqual(model.editBreak(id, start: local(12), end: local(15), reason: .vacation), .requested)
        let breaks = model.upcomingBreaks(h.id)
        XCTAssertEqual(breaks.count, 2)
        XCTAssertEqual(breaks.first { $0.state == .approved }.map { [$0.startDay, $0.endDay] }, [local(12), local(13)])
        XCTAssertEqual(breaks.first { $0.state == .pending }.map { [$0.startDay, $0.endDay] }, [local(14), local(15)])
    }

    func testGroupShortenWithdrawsAtOnce() {
        clock = date(10)
        let model = makeModel()
        let h = sharedTwoPersonHabit(model)
        _ = model.planBreak(habit: h.id, start: local(12), end: local(16))
        let id = model.upcomingBreaks(h.id)[0].id
        model.answerException(id, approve: true)
        XCTAssertEqual(model.editBreak(id, start: local(12), end: local(13), reason: .vacation), .granted)
        let b = model.upcomingBreaks(h.id)
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(b[0].state, .approved)                     // no new approval needed to shorten
        XCTAssertEqual(b[0].endDay, local(13))
    }

    /// The user's check: a 20-day streak, a 5-day break, then 1 done day gives 21. Break days never add.
    func testBreakDaysNeverCountTowardTheStreak() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        for day in 1...20 { clock = date(day); model.toggleToday(habit: h.id) }
        XCTAssertEqual(model.current(habit: h.id), 20)
        clock = date(21)
        XCTAssertEqual(model.planBreak(habit: h.id, start: local(21), end: local(25)), .granted)
        // On a break day the card shows "excused", not done, and the streak waits at 20.
        clock = date(23)
        let card = TodayViewModel(model).dueCards.first { $0.id == h.id }
        XCTAssertEqual(card?.exceptionTag, .excused)
        XCTAssertNotEqual(card?.completion, .complete)
        XCTAssertEqual(card?.flame, .ice)
        XCTAssertFalse(card?.atRisk ?? true)
        if case .streak(_, _, _, let value, _, _, let flame) = TodayViewModel(model).hero {
            XCTAssertEqual(value, 20)                              // the hero waits at 20 ...
            XCTAssertEqual(flame, .ice)                            // ... with the ice flame, not "done"
        } else { XCTFail("expected a streak hero") }
        clock = date(23, 20)                                       // 8pm on a break day: still not at risk
        XCTAssertFalse(TodayViewModel(model).dueCards.first { $0.id == h.id }?.atRisk ?? true)
        XCTAssertEqual(model.current(habit: h.id), 20)
        // One done day after the break: 21.
        clock = date(26); model.toggleToday(habit: h.id)
        XCTAssertEqual(model.current(habit: h.id), 21)
    }

    /// Documents today's behaviour (not changed yet): a check-in ON a break day counts as a done day.
    func testCheckInOnABreakDayCountsAsDoneToday() {
        clock = date(1)
        let model = makeModel()
        let h = model.addHabit(name: "Run", emoji: "🏃")
        for day in 1...20 { clock = date(day); model.toggleToday(habit: h.id) }
        clock = date(21)
        _ = model.planBreak(habit: h.id, start: local(21), end: local(25))
        clock = date(22); model.toggleToday(habit: h.id)          // tap on a break day
        XCTAssertEqual(model.current(habit: h.id), 21)            // it adds one
    }
}
