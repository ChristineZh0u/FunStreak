import Foundation

/// Period math and activation for shared streaks (plan §4, §5.1, §15 #6, #10, #11). Pure functions on dates only, so a
/// DST change never moves a period, and every phone gets the same periods from the same goal.
enum SharedStreakPeriods {
    /// The period containing `day`, or nil when the schedule asks nothing of that day (a non-due weekday or every-N day).
    static func period(containing day: LocalDay, goal: SharedStreakGoal) -> SharedStreakPeriod? {
        switch goal.schedule {
        case .daily:
            return SharedStreakPeriod(start: day, end: day)
        case .weekdays(let set) where !set.contains(where: { (1...7).contains($0) }):
            return SharedStreakPeriod(start: day, end: day)
        case .weekdays, .everyNDays:
            return goal.schedule.isDue(day) ? SharedStreakPeriod(start: day, end: day) : nil
        case .timesPerPeriod(let p, _):
            return SharedStreakPeriod(start: Schedule.periodStart(p, of: day, firstWeekday: goal.firstWeekday),
                                      end: Schedule.periodEnd(p, of: day, firstWeekday: goal.firstWeekday))
        }
    }

    /// The first period that STARTS on or after `day`.
    static func firstPeriod(startingOnOrAfter day: LocalDay, goal: SharedStreakGoal) -> SharedStreakPeriod {
        switch goal.schedule {
        case .daily:
            return SharedStreakPeriod(start: day, end: day)
        case .weekdays(let set):
            // Bounded: a set with no real weekday (1...7) behaves like every day instead of looping forever.
            for step in 0..<7 where set.contains(day.adding(step).weekday) {
                return SharedStreakPeriod(start: day.adding(step), end: day.adding(step))
            }
            return SharedStreakPeriod(start: day, end: day)
        case .everyNDays(let n, let start):
            let step = max(n, 1)
            if day <= start { return SharedStreakPeriod(start: start, end: start) }
            let k = (start.days(to: day) + step - 1) / step
            let d = start.adding(k * step)
            return SharedStreakPeriod(start: d, end: d)
        case .timesPerPeriod(let p, _):
            let s = Schedule.periodStart(p, of: day, firstWeekday: goal.firstWeekday)
            let start = s == day ? s : Schedule.nextPeriodStart(p, of: day, firstWeekday: goal.firstWeekday)
            return SharedStreakPeriod(start: start, end: Schedule.periodEnd(p, of: start, firstWeekday: goal.firstWeekday))
        }
    }

    static func next(after period: SharedStreakPeriod, goal: SharedStreakGoal) -> SharedStreakPeriod {
        firstPeriod(startingOnOrAfter: period.end.adding(1), goal: goal)
    }

    /// Every period that starts in `from...through`, in order.
    static func periods(goal: SharedStreakGoal, from: LocalDay, through: LocalDay) -> [SharedStreakPeriod] {
        var out: [SharedStreakPeriod] = []
        var p = firstPeriod(startingOnOrAfter: from, goal: goal)
        while p.start <= through {
            out.append(p)
            p = next(after: p, goal: goal)
        }
        return out
    }

    /// The start of the first period a member is required in. The creator: the first period starting on or after the
    /// goal's start day. Everyone else counts from the SAME day they join: the period that CONTAINS the join day (so
    /// a weekly or monthly joiner counts in the current week or month too). Before the goal's start day, or when the
    /// goal starts mid-period, a joiner starts where the creator starts. A finished period is never reached: the join
    /// day is the day the owner said Yes at the latest (`PublicStreakSync.answer`).
    static func activeFrom(_ m: SharedStreakMember, goal: SharedStreakGoal) -> LocalDay {
        let first = resolvedStart(goal)
        if m.isCreator || m.joinDay <= goal.startDay { return first }
        let own: LocalDay
        if case .timesPerPeriod = goal.schedule { own = period(containing: m.joinDay, goal: goal)?.start ?? m.joinDay }
        else { own = firstPeriod(startingOnOrAfter: m.joinDay, goal: goal).start }
        return max(own, first)
    }

    /// Majority rule (D10): a joiner counts for the group from the first period that starts AFTER their join day
    /// (tomorrow for a daily goal, next week for a weekly one). Before the creator's first period, from that period.
    /// The creator counts from the first period, as before.
    static func activeFromNextPeriod(_ m: SharedStreakMember, goal: SharedStreakGoal) -> LocalDay {
        let first = resolvedStart(goal)
        if m.isCreator || m.joinDay < first { return first }
        return firstPeriod(startingOnOrAfter: m.joinDay.adding(1), goal: goal).start
    }

    /// The first day the creator counts from, shown in the editor instead of the raw date ("Starts Mon, Dec 7").
    static func resolvedStart(_ goal: SharedStreakGoal) -> LocalDay {
        firstPeriod(startingOnOrAfter: goal.startDay, goal: goal).start
    }

    /// Whether one of my habits can be linked to this goal (§15 #10). A sleep habit links like any habit with the same
    /// schedule (its bedtime stays on its owner's phone, docs/SLEEP_SHARED_PLAN.md); a Screen Time limit habit never does.
    /// Every-N needs the same N and the same phase, so both count the same due days.
    static func isCompatible(_ habit: Habit, _ goal: SharedStreakGoal) -> Bool {
        guard habit.screenLimit == nil else { return false }
        switch (habit.schedule, goal.schedule) {
        case (.daily, .daily):
            return true
        case (.weekdays(let a), .weekdays(let b)):
            return a == b
        case (.timesPerPeriod(let p1, let n1), .timesPerPeriod(let p2, let n2)):
            // Majority (D7): each member keeps their own count; only the period must match.
            return p1 == p2 && (n1 == n2 || goal.usesMajority)
        case (.everyNDays(let n1, let s1), .everyNDays(let n2, let s2)):
            guard n1 == n2, n1 > 0 else { return false }
            return ((s1.days(to: s2) % n1) + n1) % n1 == 0
        default:
            return false
        }
    }

    /// The habit to link by default when joining: the one compatible habit, if exactly one exists (§15 #10).
    static func defaultLink(habits: [Habit], goal: SharedStreakGoal) -> Habit? {
        let matches = habits.filter { isCompatible($0, goal) }
        return matches.count == 1 ? matches[0] : nil
    }
}
