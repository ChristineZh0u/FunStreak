import Foundation

/// Pure streak rules. A "day" is a calendar day in the given calendar (local by default).
/// Missing a whole day resets the streak. Checking in more than once a day counts once.
struct StreakCalculator {
    var calendar: Calendar = .current

    private func days(_ checkIns: some Sequence<Date>) -> Set<Date> {
        Set(checkIns.map { calendar.startOfDay(for: $0) })
    }

    private func previous(_ day: Date) -> Date {
        calendar.date(byAdding: .day, value: -1, to: day)!
    }

    /// Run of consecutive days ending today. If today is not checked yet,
    /// the run ending yesterday still counts (the day is not over).
    func currentStreak(checkIns: some Sequence<Date>, today: Date) -> Int {
        let set = days(checkIns)
        var day = calendar.startOfDay(for: today)
        if !set.contains(day) { day = previous(day) }
        var count = 0
        while set.contains(day) {
            count += 1
            day = previous(day)
        }
        return count
    }

    /// Longest run of consecutive days ever.
    func bestStreak(checkIns: some Sequence<Date>) -> Int {
        let set = days(checkIns)
        var best = 0
        for day in set where !set.contains(previous(day)) {
            var length = 0
            var d = day
            while set.contains(d) {
                length += 1
                d = calendar.date(byAdding: .day, value: 1, to: d)!
            }
            best = max(best, length)
        }
        return best
    }

    func isCheckedIn(checkIns: some Sequence<Date>, on day: Date) -> Bool {
        days(checkIns).contains(calendar.startOfDay(for: day))
    }
}
