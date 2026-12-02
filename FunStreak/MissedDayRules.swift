import Foundation

/// Pure rules for the "did you forget to tap in?" prompt. Only DUE days matter: a habit is "missed" when the most
/// recent due day (or, for times-per-week, the just-ended week) was not met and the streak going in was 1 or more.
/// The phone never asks when it is already sure (a sleep night settled by Screen Time, or an excused day).
enum MissedDayRules {
    /// Whether to ask, which day/week was missed, and the streak the person would lose if they say "no".
    struct Outcome: Equatable {
        var ask: Bool
        var missedDay: LocalDay   // the due day missed; for times-per-week, the last day of the missed week
        var lostStreak: Int
    }

    private static let none = Outcome(ask: false, missedDay: LocalDay(year: 0, month: 1, day: 1), lostStreak: 0)

    /// Day-based schedules (daily / weekdays / every-N). `successDays` are days done; `skipped` are date-line/excused
    /// days. The missed day is the most recent DUE day strictly before today.
    static func dayBased(schedule: Schedule, successDays: Set<LocalDay>, today: LocalDay,
                         firstDay: LocalDay?, createdDay: LocalDay,
                         asked: Set<LocalDay>, phoneKnowsMiss: Bool, excusedDays: Set<LocalDay>,
                         skipped: Set<LocalDay> = []) -> Outcome {
        guard createdDay < today, let firstDay, firstDay < today else { return none }
        // The most recent due day before today, within the habit's life.
        var prev = today.adding(-1)
        while prev >= createdDay && !schedule.isDue(prev) { prev = prev.adding(-1) }
        guard prev >= createdDay, prev >= firstDay, schedule.isDue(prev) else { return none }
        guard !successDays.contains(prev), !asked.contains(prev), !excusedDays.contains(prev), !phoneKnowsMiss else { return none }
        // The streak going INTO the missed day, counting DUE occurrences only (a bonus off-day tap neither adds nor
        // breaks). Reuses the same day-based streak maths as the live streak so the shown number matches.
        let streakBefore = ScheduleStreak.dayBased(schedule, success: successDays, today: prev.adding(-1),
                                                   firstDay: firstDay, skipped: skipped)
        guard streakBefore >= 1 else { return none }
        return Outcome(ask: true, missedDay: prev, lostStreak: streakBefore)
    }

    /// Times-per-period: a period is final at its end. If the just-ended period missed its target, the streak breaks.
    /// `successDays` are days done. The missed "day" reported is the last day of that period (for the backfill rule).
    /// An excused day inside a period lowers that period's target by one (never below 1).
    static func timesPerPeriod(period p: Period, target: Int, successDays: Set<LocalDay>, today: LocalDay,
                               firstWeekday: Int, firstDay: LocalDay?, createdDay: LocalDay, asked: Set<LocalDay>,
                               excusedDays: Set<LocalDay> = []) -> Outcome {
        guard target >= 1, let firstDay, createdDay < today else { return none }
        let firstStart = Schedule.periodStart(p, of: firstDay, firstWeekday: firstWeekday)
        // The last day of the previous period: the day before this period starts.
        let lastDayOfPrev = Schedule.periodStart(p, of: today, firstWeekday: firstWeekday).adding(-1)
        guard Schedule.periodStart(p, of: lastDayOfPrev, firstWeekday: firstWeekday) >= firstStart else { return none }
        guard !asked.contains(lastDayOfPrev) else { return none }
        // The previous period missed its (excuse-discounted) target?
        guard !ScheduleStreak.periodMet(p, target: target, success: successDays, anyDayInPeriod: lastDayOfPrev,
                                        firstWeekday: firstWeekday, excused: excusedDays) else { return none }
        // Periods in a row met, up to and including the period before the missed one.
        let beforeMissed = Schedule.periodStart(p, of: lastDayOfPrev, firstWeekday: firstWeekday).adding(-1)
        let streakBefore = ScheduleStreak.periodsEndingAt(p, target: target, success: successDays, endDay: beforeMissed,
                                                          firstWeekday: firstWeekday, firstDay: firstDay, excused: excusedDays)
        guard streakBefore >= 1 else { return none }
        return Outcome(ask: true, missedDay: lastDayOfPrev, lostStreak: streakBefore)
    }
}
