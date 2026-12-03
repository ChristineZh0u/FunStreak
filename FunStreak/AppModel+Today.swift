import Foundation

/// `AppModel` as the Today screen's read surface. All streak and group maths stay in the model; this only adapts
/// existing calls to the `TodayModeling` protocol and adds a few thin queries.
extension AppModel: TodayModeling {
    var todayHabits: [Habit] { data.habits }
    var todayGroups: [FriendGroup] { data.groups }

    func current(habit: Habit.ID) -> Int { current(habit: habit, member: AppData.meID, sleep: nil) }
    func best(habit: Habit.ID) -> Int { best(habit: habit, member: AppData.meID, sleep: nil) }
    func isCompletedToday(habit: Habit.ID) -> Bool { isCheckedInToday(habit: habit, member: AppData.meID) }
    func streakPeriod(habit: Habit.ID) -> Period? { streakPeriod(habit) }
    func periodProgress(habit: Habit.ID) -> (done: Int, target: Int, period: Period)? { periodProgress(habit) }
    func myMemberID() -> UUID { AppData.meID }
    var todayNow: Date { currentTime }
    var todayCalendar: Calendar { calendar }
    var todayDisplayName: String? { hasChosenName ? displayName : nil }
    var todaySharedStreaks: [SharedStreak] { data.sharedStreaks }

    /// Due today: the schedule says the day (or night, for sleep) is due. Times-per-period is always "due".
    func isDueToday(habit: Habit.ID) -> Bool {
        let isSleep = self.habit(habit)?.sleep != nil
        return schedule(of: habit).isDue(dayKey(for: habit, sleep: isSleep))
    }

    /// Active: the habit has at least one check-in (it has started), so it can be the hero.
    func isActive(habit: Habit.ID) -> Bool {
        data.results.contains { $0.habitID == habit && $0.memberID == AppData.meID && $0.status != .none }
    }

    func sleepOutcome(habit: Habit.ID) -> SleepOutcome? { sleepStatus(habit: habit) }

    /// A one-word tag for today: an approved excuse covering today, or a pending exception for it.
    func exceptionTag(habit: Habit.ID) -> TodayViewModel.ExceptionTag? {
        let isSleep = self.habit(habit)?.sleep != nil
        let day = dayKey(for: habit, sleep: isSleep)
        if ExceptionRules.excusedDays(data.exceptions, habit: habit).contains(day) { return .excused }
        if data.exceptions.contains(where: { $0.habitID == habit && $0.state == .pending && $0.covers(day) }) { return .pending }
        return nil
    }

    /// The group's flame plus how many counted members have completed today, out of the members counted today.
    /// Members not counted (nothing due, inactive, pending, left) are in neither number, per the group rules.
    func family(group: FriendGroup) -> TodayViewModel.FamilyNumbers {
        let index = GroupStreakRules.index(effectiveResults)
        let today = todayKey
        var completed = 0, total = 0
        for m in group.members {
            let md = rules.memberDay(m, in: group, day: today, results: index, now: currentTime)
            guard md.counted else { continue }
            total += 1
            if md.complete { completed += 1 }
        }
        return TodayViewModel.FamilyNumbers(flame: flameStatus(group).flame, completed: completed, total: total)
    }
}
