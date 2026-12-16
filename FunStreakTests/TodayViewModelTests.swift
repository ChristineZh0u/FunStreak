import XCTest
@testable import FunStreak

/// A fake model so the Today presenter can be tested without iCloud, files or real streak maths.
private final class FakeToday: TodayModeling {
    var todayStartHour: Int = 0
    var habits: [Habit] = []
    var currents: [Habit.ID: Int] = [:]
    var bests: [Habit.ID: Int] = [:]
    var completed: Set<Habit.ID> = []
    var due: Set<Habit.ID> = []
    var active: Set<Habit.ID> = []
    var periods: [Habit.ID: Period] = [:]
    var progress: [Habit.ID: (done: Int, target: Int, period: Period)] = [:]
    var sleep: [Habit.ID: SleepOutcome] = [:]
    var tags: [Habit.ID: TodayViewModel.ExceptionTag] = [:]
    var nowValue = Date()
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c
    }()

    var todayHabits: [Habit] { habits }
    func current(habit: Habit.ID) -> Int { currents[habit] ?? 0 }
    func best(habit: Habit.ID) -> Int { bests[habit] ?? 0 }
    func isCompletedToday(habit: Habit.ID) -> Bool { completed.contains(habit) }
    func isDueToday(habit: Habit.ID) -> Bool { due.contains(habit) }
    func isActive(habit: Habit.ID) -> Bool { active.contains(habit) }
    func streakPeriod(habit: Habit.ID) -> Period? { periods[habit] }
    func periodProgress(habit: Habit.ID) -> (done: Int, target: Int, period: Period)? { progress[habit] }
    func sleepOutcome(habit: Habit.ID) -> SleepOutcome? { sleep[habit] }
    func exceptionTag(habit: Habit.ID) -> TodayViewModel.ExceptionTag? { tags[habit] }
    func myMemberID() -> UUID { AppData.meID }
    var savesAvailableValue = 0
    var savesAvailable: Int { savesAvailableValue }
    var todayNow: Date { nowValue }
    var todayCalendar: Calendar { cal }
    var name: String?
    var todayDisplayName: String? { name }
    var shared: [SharedStreak] = []
    var statuses: [UUID: SharedStreakStatus] = [:]
    var todaySharedStreaks: [SharedStreak] { shared }
    func sharedStatus(_ s: SharedStreak) -> SharedStreakStatus {
        statuses[s.id] ?? SharedStreakStatus(state: .active, current: 0, best: 0, currentPeriod: nil, waitingOn: [])
    }
}

final class TodayViewModelTests: XCTestCase {
    private var f = FakeToday()
    private var vm: TodayViewModel { TodayViewModel(f) }

    private func date(_ h: Int, _ day: Int = 10, _ month: Int = 3) -> Date {
        f.cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: h))!
    }
    private func makeHabit(_ name: String) -> Habit { Habit(name: name, emoji: "⭐️") }

    override func setUp() { f = FakeToday() }

    // MARK: Hero

    func testHeroPicksLongestActiveStreak() {
        let a = makeHabit("Run"); let b = makeHabit("Read")
        f.habits = [a, b]; f.active = [a.id, b.id]
        f.currents = [a.id: 5, b.id: 12]
        if case .streak(let id, _, _, let v, _, _, _) = vm.hero { XCTAssertEqual(id, b.id); XCTAssertEqual(v, 12) }
        else { XCTFail("expected a streak hero") }
    }

    func testHeroTieKeepsListOrder() {
        let a = makeHabit("Run"); let b = makeHabit("Read")
        f.habits = [a, b]; f.active = [a.id, b.id]
        f.currents = [a.id: 7, b.id: 7]
        if case .streak(let id, _, _, _, _, _, _) = vm.hero { XCTAssertEqual(id, a.id) } else { XCTFail() }
    }

    func testHeroNoneWhenNoStreak() {
        let a = makeHabit("Run"); f.habits = [a]; f.active = [a.id]; f.currents = [a.id: 0]
        XCTAssertEqual(vm.hero, .none)
    }

    func testHeroSkipsInactive() {
        let a = makeHabit("Run"); let b = makeHabit("Read")
        f.habits = [a, b]; f.active = [b.id]      // a never checked in
        f.currents = [a.id: 99, b.id: 3]
        if case .streak(let id, _, _, let v, _, _, _) = vm.hero { XCTAssertEqual(id, b.id); XCTAssertEqual(v, 3) } else { XCTFail() }
    }

    func testHeroUnitFollowsPeriod() {
        let a = makeHabit("Gym"); f.habits = [a]; f.active = [a.id]; f.currents = [a.id: 4]; f.periods = [a.id: .month]
        if case .streak(_, _, _, _, let unit, _, _) = vm.hero { XCTAssertEqual(unit, .month) } else { XCTFail() }
    }

    // MARK: Cards and sections

    func testNotDueGoesToItsOwnSection() {
        let a = makeHabit("Run"); let b = makeHabit("Read")
        f.habits = [a, b]; f.active = [a.id, b.id]; f.due = [a.id]   // b not due today
        XCTAssertEqual(vm.dueCards.map(\.id), [a.id])
        XCTAssertEqual(vm.notDueCards.map(\.id), [b.id])
    }

    func testPeriodHabitStaysInMainListUntilMet() {
        let a = makeHabit("Gym"); f.habits = [a]; f.active = [a.id]; f.due = [a.id]
        f.progress = [a.id: (done: 1, target: 3, period: .week)]; f.periods = [a.id: .week]
        XCTAssertEqual(vm.dueCards.first?.completion, .incomplete)
        f.progress = [a.id: (done: 3, target: 3, period: .week)]
        XCTAssertEqual(vm.dueCards.first?.completion, .complete)   // target met = complete, still in the list
        XCTAssertTrue(vm.notDueCards.isEmpty)
    }

    func testSleepStatesMapToCompletion() {
        let a = Habit(name: "Sleep", emoji: "😴", sleep: SleepSettings())
        f.habits = [a]; f.active = [a.id]; f.due = [a.id]
        f.sleep = [a.id: .failed]
        XCTAssertEqual(vm.dueCards.first?.completion, .sleepFailed)
        f.sleep = [a.id: .passed]
        XCTAssertEqual(vm.dueCards.first?.completion, .complete)
    }

    func testExceptionTagShown() {
        let a = makeHabit("Run"); f.habits = [a]; f.active = [a.id]; f.due = [a.id]; f.tags = [a.id: .excused]
        XCTAssertEqual(vm.dueCards.first?.exceptionTag, .excused)
    }

    // MARK: At risk

    func testAtRiskAfterSixPM() {
        let a = makeHabit("Run"); f.habits = [a]; f.active = [a.id]; f.due = [a.id]; f.currents = [a.id: 5]
        f.nowValue = date(19)                 // 7pm
        XCTAssertTrue(vm.dueCards.first?.atRisk ?? false)
        f.nowValue = date(9)                  // 9am
        XCTAssertFalse(vm.dueCards.first?.atRisk ?? true)
    }

    func testNotAtRiskWhenStreakZero() {
        let a = makeHabit("Run"); f.habits = [a]; f.active = [a.id]; f.due = [a.id]; f.currents = [a.id: 0]
        f.nowValue = date(20)
        XCTAssertFalse(vm.dueCards.first?.atRisk ?? true)
    }

    func testNotAtRiskWhenComplete() {
        let a = makeHabit("Run"); f.habits = [a]; f.active = [a.id]; f.due = [a.id]; f.currents = [a.id: 5]
        f.completed = [a.id]; f.nowValue = date(20)
        XCTAssertFalse(vm.dueCards.first?.atRisk ?? true)
    }

    func testAtRiskAcrossDST() {
        // US DST forward 2026-03-08. 7pm on the 9th (just after) is still >= 18:00 local.
        let a = makeHabit("Run"); f.habits = [a]; f.active = [a.id]; f.due = [a.id]; f.currents = [a.id: 5]
        f.nowValue = date(19, 9)
        XCTAssertTrue(vm.dueCards.first?.atRisk ?? false)
    }


    func testEmptyAndNoSharedStreakStates() {
        XCTAssertTrue(vm.hasNoHabits)
        XCTAssertTrue(vm.sharedCards.isEmpty)
        let a = makeHabit("Run"); f.habits = [a]
        XCTAssertFalse(vm.hasNoHabits)
    }
}

final class AtRiskPolicyTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c
    }()
    private func at(_ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: h))! }

    func testBoundary() {
        XCTAssertFalse(AtRiskPolicy.isAtRisk(due: true, completedToday: false, currentStreak: 3, now: at(17), calendar: cal))
        XCTAssertTrue(AtRiskPolicy.isAtRisk(due: true, completedToday: false, currentStreak: 3, now: at(18), calendar: cal))
    }
    func testGuards() {
        XCTAssertFalse(AtRiskPolicy.isAtRisk(due: false, completedToday: false, currentStreak: 3, now: at(20), calendar: cal))
        XCTAssertFalse(AtRiskPolicy.isAtRisk(due: true, completedToday: true, currentStreak: 3, now: at(20), calendar: cal))
        XCTAssertFalse(AtRiskPolicy.isAtRisk(due: true, completedToday: false, currentStreak: 0, now: at(20), calendar: cal))
    }
}

extension TodayViewModelTests {
    // MARK: Header and sheet title (campfire restyle)

    func testGreetingFollowsTheLocalHour() {
        XCTAssertEqual(TodayViewModel.DayPart(hour: 5), .morning)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 11), .morning)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 12), .afternoon)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 16), .afternoon)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 17), .evening)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 20), .evening)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 21), .night)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 0), .night)
        XCTAssertEqual(TodayViewModel.DayPart(hour: 4), .night)

        f.nowValue = date(8)
        XCTAssertEqual(vm.greeting, tr("Good morning ✨"), "no name chosen")
        f.name = "Sam"
        XCTAssertEqual(vm.greeting, tr("Good morning, \("Sam") ✨"))
        f.nowValue = date(14)
        XCTAssertEqual(vm.greeting, tr("Good afternoon, \("Sam") ✨"))
        f.nowValue = date(19)
        XCTAssertEqual(vm.greeting, tr("Good evening, \("Sam") ✨"))
        f.nowValue = date(23)
        f.name = "  "
        XCTAssertEqual(vm.greeting, tr("Good night ✨"), "a blank name is no name")
    }

    func testTodayCountsHabitsAndHowManyToGo() {
        let read = makeHabit("Read"), gym = makeHabit("Gym"), sleep = makeHabit("Walk"), off = makeHabit("Off day")
        f.habits = [read, gym, sleep, off]
        f.due = [read.id, sleep.id]
        f.completed = [read.id]
        f.progress = [gym.id: (2, 3, .week)]
        f.periods = [gym.id: .week]
        f.nowValue = date(9)
        // Read done, Gym 2 of 3 and not ticked today, Walk not done; "Off day" is not due and not counted.
        XCTAssertEqual(vm.todayCounts.habits, 3)
        XCTAssertEqual(vm.todayCounts.toGo, 2)
        // Ticking Gym today counts it as done for today even though the week target is not met yet.
        f.completed.insert(gym.id)
        XCTAssertEqual(vm.todayCounts.toGo, 1)
        // An excused habit needs nothing today.
        f.tags = [sleep.id: .excused]
        XCTAssertEqual(vm.todayCounts.toGo, 0)
    }

    func testCardsCarryBestAndTodaysTick() {
        let gym = makeHabit("Gym")
        f.habits = [gym]
        f.bests = [gym.id: 12]
        f.progress = [gym.id: (1, 3, .week)]
        f.completed = [gym.id]
        let card = vm.dueCards.first
        XCTAssertEqual(card?.best, 12)
        XCTAssertEqual(card?.doneToday, true)
        XCTAssertEqual(card?.completion, .incomplete, "the week target is not met yet")
    }
}

extension TodayViewModelTests {
    // MARK: Shared streak cards (M2b)

    private func row(_ id: UUID, _ name: String, _ state: MemberPeriodState, done: Int, target: Int, user: String? = nil) -> SharedStreakProgress {
        SharedStreakProgress(memberID: id, userID: user ?? name, name: name, done: done, target: target, state: state,
                             met: done >= target, settled: false)
    }

    private func streak(_ schedule: Schedule) -> SharedStreak {
        let day = LocalDay(year: 2026, month: 12, day: 1)
        return SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Gym Together", emoji: "🏋️", schedule: schedule, startDay: day,
                                                               firstWeekday: 2),
                            members: [], createdDay: day)
    }

    func testSharedCardPutsMeFirstThenJoinOrderWithoutRanking() {
        let s = streak(.timesPerPeriod(.week, 3))
        let sam = UUID(), kai = UUID()
        let period = SharedStreakPeriod(start: LocalDay(year: 2026, month: 11, day: 30), end: LocalDay(year: 2026, month: 12, day: 6))
        let eval = PeriodEvaluation(period: period, outcome: .open, isFinal: false, allMet: false,
                                    progress: [row(sam, "Sam", .active, done: 3, target: 3),
                                               row(AppData.meID, "Alex", .active, done: 2, target: 3),
                                               row(kai, "Kai", .joining, done: 0, target: 3)])
        let card = TodayViewModel.sharedCard(s, SharedStreakStatus(state: .active, current: 8, best: 9, currentPeriod: eval, waitingOn: []))
        XCTAssertEqual(card.lines.map(\.name), ["Alex", "Sam", "Kai"], "me first, then join order (not by progress)")
        XCTAssertEqual(card.lines.map(\.kind), [.progress(done: 2, target: 3), .progress(done: 3, target: 3), .joining])
        XCTAssertEqual(card.total?.done, 5)
        XCTAssertEqual(card.total?.target, 6, "a joining person is not in the total")
        XCTAssertEqual(card.unit, .week)
        XCTAssertEqual(card.current, 8)
    }

    /// The hourglass uses each member's own saved zone, not the reader's: 23:00 in Shanghai is 07:00 in LA.
    func testTheHourglassUsesEachMembersOwnZone() {
        var s = streak(.daily)
        let kai = UUID(), sam = UUID(), habit = UUID()
        let d = LocalDay(year: 2026, month: 12, day: 2)
        s.members = [SharedStreakMember(memberID: kai, userID: "Kai", name: "Kai", habitID: habit, joinDay: s.createdDay, isCreator: true, timeZoneID: "Asia/Shanghai"),
                     SharedStreakMember(memberID: sam, userID: "Sam", name: "Sam", habitID: habit, joinDay: s.createdDay, isCreator: false, timeZoneID: "America/Los_Angeles")]
        let eval = PeriodEvaluation(period: SharedStreakPeriod(start: d, end: d), outcome: .open, isFinal: false, allMet: false,
                                    progress: [row(kai, "Kai", .active, done: 0, target: 1), row(sam, "Sam", .active, done: 0, target: 1)])
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = c.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 23))!
        let card = TodayViewModel.sharedCard(s, SharedStreakStatus(state: .active, current: 5, best: 5, currentPeriod: eval, waitingOn: []),
                                             streaks: [kai: 5, sam: 5], now: now)
        XCTAssertEqual(card.lines.first { $0.id == kai }?.mark, .hourglass, "Kai's day ends in 1 h, in Shanghai")
        XCTAssertEqual(card.lines.first { $0.id == sam }?.mark, StreakMark.none, "Sam's day has 17 h left, in LA")
    }

    func testSharedCardShowsAPersonOnceAfterARejoinAndHasNoTotalForDayGoals() {
        let s = streak(.daily)
        let old = UUID(), new = UUID()
        let p = SharedStreakPeriod(start: LocalDay(year: 2026, month: 12, day: 2), end: LocalDay(year: 2026, month: 12, day: 2))
        let eval = PeriodEvaluation(period: p, outcome: .waiting, isFinal: false, allMet: false,
                                    progress: [row(AppData.meID, "Alex", .active, done: 1, target: 1),
                                               row(old, "Sam", .excused, done: 0, target: 1, user: "u-sam"),
                                               row(new, "Sam", .joining, done: 0, target: 1, user: "u-sam")])
        let card = TodayViewModel.sharedCard(s, SharedStreakStatus(state: .waiting(needed: 1), current: 0, best: 0, currentPeriod: eval, waitingOn: []))
        XCTAssertEqual(card.lines.map(\.id), [AppData.meID, new])
        XCTAssertNil(card.total)
        XCTAssertEqual(card.state, .waiting(needed: 1))
    }

    func testEndedSharedStreaksAreNotOnToday() {
        var ended = streak(.daily)
        ended.endedDay = LocalDay(year: 2026, month: 12, day: 2)
        f.shared = [streak(.daily), ended]
        XCTAssertEqual(vm.sharedCards.count, 1)
    }

    // MARK: One card per habit

    private func linked(_ habit: Habit, others: [String] = ["Sam", "Kai"], pub: PublicShare? = nil) -> SharedStreak {
        let day = LocalDay(year: 2026, month: 12, day: 1)
        var s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: day, firstWeekday: 2),
                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Me", habitID: habit.id, joinDay: day,
                                                          isCreator: true, timeZoneID: "America/Los_Angeles")] +
                                      others.map { SharedStreakMember(memberID: UUID(), userID: nil, name: $0, habitID: UUID(), joinDay: day,
                                                                      timeZoneID: "America/Los_Angeles") },
                             createdDay: day)
        s.pub = pub
        return s
    }

    private func status(_ s: SharedStreak, met: [Bool], together: Int) -> SharedStreakStatus {
        let period = SharedStreakPeriod(start: LocalDay(year: 2026, month: 12, day: 6), end: LocalDay(year: 2026, month: 12, day: 6))
        let rows = zip(s.members, met).map { m, ok in
            row(m.memberID, m.name, .active, done: ok ? 1 : 0, target: 1)
        }
        return SharedStreakStatus(state: .active, current: together, best: together,
                                  currentPeriod: PeriodEvaluation(period: period, outcome: .open, isFinal: false, allMet: !met.contains(false), progress: rows),
                                  waitingOn: [])
    }

    func testAHabitInARunningSharedStreakHasOneCardWithABadgeAndNoSectionCard() {
        let h = makeHabit("Read"); f.habits = [h]; f.due = [h.id]; f.currents = [h.id: 24]
        let s = linked(h)
        f.shared = [s]
        f.statuses[s.id] = status(s, met: [true, true, false], together: 12)
        let badge = vm.dueCards.first?.shared
        XCTAssertEqual(badge?.streakID, s.id)
        XCTAssertEqual(badge?.people, 3)
        XCTAssertEqual(badge?.together, 12)
        XCTAssertEqual(badge?.met, 2)
        XCTAssertEqual(badge?.counted, 3)
        XCTAssertTrue(vm.sharedCards.isEmpty, "the same streak is not shown a second time")
        XCTAssertTrue(vm.hasMoreShared, "See all still lists it")
    }

    func testAStreakThatNeedsSomethingKeepsItsSectionCardAndHasNoBadge() {
        let h = makeHabit("Read"); f.habits = [h]; f.due = [h.id]
        // Owner alone: waiting for others.
        let alone = linked(h, others: [])
        f.shared = [alone]
        f.statuses[alone.id] = SharedStreakStatus(state: .waiting(needed: 1), current: 0, best: 0, currentPeriod: nil, waitingOn: [])
        XCTAssertNil(vm.dueCards.first?.shared)
        XCTAssertEqual(vm.sharedCards.map(\.id), [alone.id])
    }

    func testADeletedHabitLeavesTheStreakInTheSection() {
        let gone = makeHabit("Read")
        let s = linked(gone)
        f.habits = []                       // the habit is no longer on Today
        f.shared = [s]
        XCTAssertEqual(vm.sharedCards.map(\.id), [s.id])
    }

    // MARK: The one "needs you" banner

    func testNoBannerWhenEverythingIsOnHabitCards() {
        let h = makeHabit("Read"); f.habits = [h]; f.due = [h.id]
        let s = linked(h)
        f.shared = [s]
        f.statuses[s.id] = status(s, met: [true, false, false], together: 3)
        XCTAssertNil(vm.needsYou)
    }

    func testAnOwnerAloneGetsABannerThatOpensThatStreak() {
        let h = makeHabit("Read"); f.habits = [h]; f.due = [h.id]
        let s = linked(h, others: [])
        f.shared = [s]
        f.statuses[s.id] = SharedStreakStatus(state: .waiting(needed: 1), current: 0, best: 0, currentPeriod: nil, waitingOn: [])
        XCTAssertEqual(vm.needsYou?.streakID, s.id)
        XCTAssertEqual(vm.needsYou?.count, 1)
    }

    func testSeveralNeedsGiveOneCountedBannerForTheList() {
        let h = makeHabit("Read"); f.habits = [h]; f.due = [h.id]
        let a = linked(h, others: []), b = linked(h, others: [])
        f.shared = [a, b]
        for s in [a, b] { f.statuses[s.id] = SharedStreakStatus(state: .waiting(needed: 1), current: 0, best: 0, currentPeriod: nil, waitingOn: []) }
        XCTAssertNil(vm.needsYou?.streakID, "several: the banner opens the list")
        XCTAssertEqual(vm.needsYou?.count, 2)
    }

    func testADeletedHabitSaysTheStreakNeedsOne() {
        let gone = makeHabit("Read")
        f.habits = []
        f.shared = [linked(gone)]
        XCTAssertEqual(vm.needsYou?.text, tr("1 shared streak needs a habit"))
    }
}
