import Foundation

/// `AppModel` as the Today screen's read surface. All streak and group maths stay in the model; this only adapts
/// existing calls to the `TodayModeling` protocol and adds a few thin queries.
extension AppModel: TodayModeling {
    var todayHabits: [Habit] { data.habits }

    func current(habit: Habit.ID) -> Int { current(habit: habit, member: AppData.meID, sleep: nil) }
    func best(habit: Habit.ID) -> Int { best(habit: habit, member: AppData.meID, sleep: nil) }
    func isCompletedToday(habit: Habit.ID) -> Bool { isCheckedInToday(habit: habit, member: AppData.meID) }
    func streakPeriod(habit: Habit.ID) -> Period? { streakPeriod(habit) }
    func periodProgress(habit: Habit.ID) -> (done: Int, target: Int, period: Period)? { periodProgress(habit) }
    func myMemberID() -> UUID { AppData.meID }
    var todayNow: Date { currentTime }
    var todayCalendar: Calendar { calendar }
    var todayStartHour: Int { dayStartHour }
    var todayDisplayName: String? { hasChosenName ? displayName : nil }
    var todaySharedStreaks: [SharedStreak] { data.sharedStreaks.filter { $0.pub?.joinState != .leaving } }   // a leaver waits out of sight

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

    func limitToday(habit id: Habit.ID) -> ScreenLimitVerdict? {
        guard let h = habit(id), h.screenLimit != nil else { return nil }
        return limitVerdict(habit: h, day: limitToday)
    }

    /// A one-word tag for today: an approved excuse covering today, or a pending exception for it.
    func exceptionTag(habit: Habit.ID) -> TodayViewModel.ExceptionTag? {
        let isSleep = self.habit(habit)?.sleep != nil
        let day = dayKey(for: habit, sleep: isSleep)
        if ExceptionRules.excusedDays(data.exceptions, habit: habit).contains(day) { return .excused }
        if data.exceptions.contains(where: { $0.habitID == habit && $0.state == .pending && $0.covers(day) }) { return .pending }
        return nil
    }
}
