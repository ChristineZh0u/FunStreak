import Foundation

/// Pure rules for streak exceptions (vacation / emergency / sick / planned break). An excused day neither breaks the
/// streak nor adds to it: it is passed to `DayStreak` as a "skipped" day, exactly like a date-line gap.
enum ExceptionRules {
    static let maxExcusedPer90Days = 14
    static let maxBreakLength = 14          // a planned break is at most 14 days
    static let maxBreakLeadDays = 60        // and can't start more than 60 days ahead

    /// All days covered by approved exceptions for a habit, within the given set of exceptions.
    static func excusedDays(_ exceptions: [StreakException], habit: UUID) -> Set<LocalDay> {
        var days = Set<LocalDay>()
        for e in exceptions where e.habitID == habit && e.state == .approved {
            var d = e.startDay
            while d <= e.endDay { days.insert(d); d = d.adding(1) }
        }
        return days
    }

    /// How many excused days this habit uses in the rolling 90-day cap window: the 90 days ending `today`, plus
    /// any days already set aside ahead (a planned break counts against the cap too, not only past days).
    static func usedInWindow(_ exceptions: [StreakException], habit: UUID, today: LocalDay) -> Int {
        let from = today.adding(-90)
        return excusedDays(exceptions, habit: habit).filter { $0 > from }.count
    }

    /// Whether a personal habit may add `count` more excused days without passing the rolling cap.
    static func withinCap(_ exceptions: [StreakException], habit: UUID, today: LocalDay, adding count: Int = 1) -> Bool {
        usedInWindow(exceptions, habit: habit, today: today) + count <= maxExcusedPer90Days
    }

    enum PlannedBreakError: Error, Equatable { case tooLong, tooFarAhead, backwards, inThePast, overCap }

    /// Validates a planned break for a personal habit. A group habit's limits are the same, but approval is separate.
    static func validateBreak(start: LocalDay, end: LocalDay, today: LocalDay,
                              exceptions: [StreakException], habit: UUID) -> PlannedBreakError? {
        guard end >= start else { return .backwards }
        guard start >= today else { return .inThePast }                    // a break starts today or later
        guard today.days(to: start) <= maxBreakLeadDays else { return .tooFarAhead }
        let length = start.days(to: end) + 1
        guard length <= maxBreakLength else { return .tooLong }
        if !withinCap(exceptions, habit: habit, today: today, adding: length) { return .overCap }
        return nil
    }

    /// Whether a single day may be excused by a request now: yesterday, or a future day within the lead limit, and not a
    /// day that is already too old to touch.
    static func canRequestDay(_ day: LocalDay, today: LocalDay) -> Bool {
        day == today.adding(-1) || (day >= today && today.days(to: day) <= maxBreakLeadDays)
    }
}
