import XCTest
@testable import FunStreak

/// A fake model so the Today presenter can be tested without iCloud, files or real streak maths.
private final class FakeToday: TodayModeling {
    var habits: [Habit] = []
    var groups: [FriendGroup] = []
    var currents: [Habit.ID: Int] = [:]
    var bests: [Habit.ID: Int] = [:]
    var completed: Set<Habit.ID> = []
    var due: Set<Habit.ID> = []
    var active: Set<Habit.ID> = []
    var periods: [Habit.ID: Period] = [:]
    var progress: [Habit.ID: (done: Int, target: Int, period: Period)] = [:]
    var sleep: [Habit.ID: SleepOutcome] = [:]
    var tags: [Habit.ID: TodayViewModel.ExceptionTag] = [:]
    var families: [FriendGroup.ID: TodayViewModel.FamilyNumbers] = [:]
    var nowValue = Date()
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c
    }()

    var todayHabits: [Habit] { habits }
    var todayGroups: [FriendGroup] { groups }
    func current(habit: Habit.ID) -> Int { currents[habit] ?? 0 }
    func best(habit: Habit.ID) -> Int { bests[habit] ?? 0 }
    func isCompletedToday(habit: Habit.ID) -> Bool { completed.contains(habit) }
    func isDueToday(habit: Habit.ID) -> Bool { due.contains(habit) }
    func isActive(habit: Habit.ID) -> Bool { active.contains(habit) }
    func streakPeriod(habit: Habit.ID) -> Period? { periods[habit] }
    func periodProgress(habit: Habit.ID) -> (done: Int, target: Int, period: Period)? { progress[habit] }
    func sleepOutcome(habit: Habit.ID) -> SleepOutcome? { sleep[habit] }
    func exceptionTag(habit: Habit.ID) -> TodayViewModel.ExceptionTag? { tags[habit] }
    func family(group: FriendGroup) -> TodayViewModel.FamilyNumbers { families[group.id] ?? .init(flame: 0, completed: 0, total: 0) }
    func myMemberID() -> UUID { AppData.meID }
    var savesAvailableValue = 0
    var savesAvailable: Int { savesAvailableValue }
    var todayNow: Date { nowValue }
    var todayCalendar: Calendar { cal }
    var name: String?
    var todayDisplayName: String? { name }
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

    // MARK: Family

    func testFamilyNumbersExcludeNotCounted() {
        let g = FriendGroup(name: "Fam", createdAt: .now, createdDay: LocalDay(year: 2026, month: 3, day: 1), suggestedGoal: nil, members: [])
        f.groups = [g]
        f.families = [g.id: .init(flame: 18, completed: 3, total: 4)]
        let card = vm.familyCards.first
        XCTAssertEqual(card?.numbers.flame, 18)
        XCTAssertEqual(card?.numbers.completed, 3)
        XCTAssertEqual(card?.numbers.total, 4)
        XCTAssertFalse(card?.numbers.allDone ?? true)
    }

    func testFamilyAllDone() {
        let g = FriendGroup(name: "Fam", createdAt: .now, createdDay: LocalDay(year: 2026, month: 3, day: 1), suggestedGoal: nil, members: [])
        f.groups = [g]; f.families = [g.id: .init(flame: 5, completed: 4, total: 4)]
        XCTAssertTrue(vm.familyCards.first?.numbers.allDone ?? false)
    }

    func testEmptyAndNoGroupStates() {
        XCTAssertTrue(vm.hasNoHabits)
        XCTAssertFalse(vm.hasGroups)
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
