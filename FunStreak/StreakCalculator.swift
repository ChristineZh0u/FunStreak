import Foundation

/// Pure streak rules on local dates. Missing a whole day resets the streak. Checking in twice a day counts once.
/// If today is not done yet, the run ending yesterday still counts (the day is not over).
enum DayStreak {
    /// A day the person never lived locally (a flight east across the date line) does not break a run.
    /// `skipped` holds such dates; see `skippedDays`.
    static func current(_ days: Set<LocalDay>, today: LocalDay, skipped: Set<LocalDay> = []) -> Int {
        var day = today
        if !days.contains(day) { day = day.adding(-1) }
        var count = 0
        while true {
            if days.contains(day) { count += 1 } else if !skipped.contains(day) { break }
            day = day.adding(-1)
        }
        return count
    }

    static func best(_ days: Set<LocalDay>, skipped: Set<LocalDay> = []) -> Int {
        var best = 0
        for start in days where !days.contains(start.adding(-1)) && !skipped.contains(start.adding(-1)) {
            var length = 0
            var d = start
            while days.contains(d) || skipped.contains(d) {
                if days.contains(d) { length += 1 }
                d = d.adding(1)
            }
            best = max(best, length)
        }
        return best
    }

    /// Dates skipped by a time-zone jump: a one-day gap between two results whose time zones differ by 12 h or more,
    /// moving to the later zone (for example Honolulu to Tokyo). Going the other way repeats a date; it counts once.
    static func skippedDays(_ results: [(day: LocalDay, timeZoneID: String)]) -> Set<LocalDay> {
        let sorted = results.sorted { $0.day < $1.day }
        var skipped = Set<LocalDay>()
        for (a, b) in zip(sorted, sorted.dropFirst()) where a.day.days(to: b.day) == 2 {
            guard let za = TimeZone(identifier: a.timeZoneID), let zb = TimeZone(identifier: b.timeZoneID) else { continue }
            let jump = zb.secondsFromGMT(for: b.day.start(in: zb)) - za.secondsFromGMT(for: a.day.start(in: za))
            if jump >= 12 * 3600 { skipped.insert(a.day.adding(1)) }
        }
        return skipped
    }
}

/// Date-based front end kept for the existing callers and tests. A "day" is a calendar day in `calendar`.
struct StreakCalculator {
    /// Follows the phone's time zone and calendar when they change (travel, DST), instead of the ones at launch (review 1.5).
    var calendar: Calendar = .autoupdatingCurrent

    private func days(_ checkIns: some Sequence<Date>) -> Set<LocalDay> {
        Set(checkIns.map { LocalDay($0, in: calendar.timeZone) })
    }

    func currentStreak(checkIns: some Sequence<Date>, today: Date) -> Int {
        DayStreak.current(days(checkIns), today: LocalDay(today, in: calendar.timeZone))
    }

    func bestStreak(checkIns: some Sequence<Date>) -> Int { DayStreak.best(days(checkIns)) }

    func isCheckedIn(checkIns: some Sequence<Date>, on day: Date) -> Bool {
        days(checkIns).contains(LocalDay(day, in: calendar.timeZone))
    }
}
