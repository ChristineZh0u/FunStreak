import Foundation

/// Pure rules for the "did you forget to tap in?" prompt. A habit is "missed yesterday" when the previous local day was
/// due, had no check-in, and the streak going into that day was 1 or more. The phone only asks when it is not already sure
/// (so sleep nights it decided through Screen Time, and the honest "I stayed up" miss, are never asked about).
enum MissedDayRules {
    /// Whether to ask about a habit's previous day, and the streak the person would lose if they say "no".
    struct Outcome: Equatable {
        var ask: Bool
        var lostStreak: Int
    }

    /// `successDays`  the days that count toward the streak (passed sleep nights, or done daily days).
    /// `previousDay`  the day before today's day-key for this habit (yesterday, or last night for a sleep habit).
    /// `firstDay`     the earliest day this habit has any result for; nil means the habit never recorded anything.
    /// `createdDay`   the day the habit was linked/created; a habit born today is skipped.
    /// `alreadyAsked` true when the prompt already asked about `previousDay`.
    /// `phoneKnowsMiss` true for a sleep night the phone already settled as a miss (Screen Time fail, or honest "stayed up").
    /// `skipped`      time-zone days that never happened locally (date-line jump), passed through to the streak maths.
    static func outcome(successDays: Set<LocalDay>, previousDay: LocalDay, today: LocalDay,
                        firstDay: LocalDay?, createdDay: LocalDay,
                        alreadyAsked: Bool, phoneKnowsMiss: Bool, skipped: Set<LocalDay> = []) -> Outcome {
        let no = Outcome(ask: false, lostStreak: 0)
        // A brand-new habit (made today, or with no history before today) is never nagged.
        guard createdDay < today, let firstDay, firstDay < today else { return no }
        // The previous day must be a real local day on or after the habit began.
        guard previousDay < today, previousDay >= createdDay else { return no }
        // Already done that day, or already asked, or the phone already knows it was a miss: do not ask.
        guard !successDays.contains(previousDay), !alreadyAsked, !phoneKnowsMiss else { return no }
        // The streak going INTO the previous day (the run that ended the day before it). 0 means nothing to lose.
        let streakBefore = DayStreak.current(successDays, today: previousDay.adding(-1), skipped: skipped)
        guard streakBefore >= 1 else { return no }
        return Outcome(ask: true, lostStreak: streakBefore)
    }
}
