import Foundation

/// A repeating period for a "times per period" habit. The streak counts in these units.
enum Period: String, Hashable, Codable, CaseIterable { case week, month, year }

/// How often a habit is due. Only DUE days count toward or break the streak; a non-due day is skipped.
/// Version-safe over sharing: an older record with no schedule means `.daily` (see `init(from:)`).
enum Schedule: Hashable, Codable {
    /// Every day (the default; v1 behaviour).
    case daily
    /// Certain weekdays. Weekday numbers are 1=Sunday ... 7=Saturday (Gregorian), the same on every phone.
    case weekdays(Set<Int>)
    /// A number of times per period (week, month or year), on any days. Streak counts in that period's unit.
    case timesPerPeriod(Period, Int)
    /// Every N days, counting from a start date. N is 2...30.
    case everyNDays(n: Int, start: LocalDay)

    // MARK: Limits (shared with the editor and the untrusted-input check)

    static let minEveryN = 2
    static let maxEveryN = 30
    /// The largest target per period. Week 6, month 28, year 365.
    static func maxTimes(_ p: Period) -> Int { switch p { case .week: 6; case .month: 28; case .year: 365 } }

    /// The period this schedule counts in, if it is a times-per-period schedule.
    var period: Period? { if case .timesPerPeriod(let p, _) = self { return p } else { return nil } }

    /// Whether the streak and label count in a period unit (week/month/year) rather than days.
    var countsInPeriods: Bool { period != nil }

    /// A plain-words summary for the editor's Repeat row subtitle.
    var summary: String {
        switch self {
        case .daily: return tr("Every day")
        case .weekdays(let set):
            if set.isEmpty { return tr("Every day") }
            return set.sorted().map { Schedule.weekdayShort($0) }.joined(separator: ", ")
        case .timesPerPeriod(let p, let n):
            switch p {
            case .week: return tr("\(n) times a week")
            case .month: return tr("\(n) times a month")
            case .year: return tr("\(n) times a year")
            }
        case .everyNDays(let n, _): return tr("Every \(n) days")
        }
    }

    /// Short localized weekday name for 1=Sun ... 7=Sat.
    static func weekdayShort(_ weekday: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = .current
        let symbols = cal.shortWeekdaySymbols        // index 0 = Sunday
        let i = (weekday - 1) % 7
        return symbols.indices.contains(i) ? symbols[i] : "?"
    }

    /// Whether the given day is due. A times-per-period schedule makes every day eligible for a tap (the "is the
    /// target met yet" test lives in the period helpers), so `isDue` returns true for it.
    func isDue(_ day: LocalDay) -> Bool {
        switch self {
        case .daily: return true
        case .weekdays(let set): return set.contains(day.weekday)
        case .timesPerPeriod: return true
        case .everyNDays(let n, let start):
            guard day >= start, n >= 1 else { return false }
            return start.days(to: day) % n == 0
        }
    }

    // MARK: Period boundaries (week / month / year), first-weekday aware, DST-safe (dates only)

    /// The first day of the period containing `day`.
    static func periodStart(_ p: Period, of day: LocalDay, firstWeekday: Int) -> LocalDay {
        switch p {
        case .week:
            let back = (day.weekday - firstWeekday + 7) % 7
            return day.adding(-back)
        case .month: return LocalDay(year: day.year, month: day.month, day: 1)
        case .year:  return LocalDay(year: day.year, month: 1, day: 1)
        }
    }

    /// The first day of the period after the one containing `day`.
    static func nextPeriodStart(_ p: Period, of day: LocalDay, firstWeekday: Int) -> LocalDay {
        let start = periodStart(p, of: day, firstWeekday: firstWeekday)
        switch p {
        case .week: return start.adding(7)
        case .month: return (start.month == 12 ? LocalDay(year: start.year + 1, month: 1, day: 1)
                                               : LocalDay(year: start.year, month: start.month + 1, day: 1))
        case .year: return LocalDay(year: start.year + 1, month: 1, day: 1)
        }
    }

    /// The last day of the period containing `day` (handles 28..31-day months and leap Februarys).
    static func periodEnd(_ p: Period, of day: LocalDay, firstWeekday: Int) -> LocalDay {
        nextPeriodStart(p, of: day, firstWeekday: firstWeekday).adding(-1)
    }

    /// The week helper kept for the weekday picker order and existing call sites.
    static func weekStart(of day: LocalDay, firstWeekday: Int) -> LocalDay { periodStart(.week, of: day, firstWeekday: firstWeekday) }

    // MARK: Validation (untrusted input from a shared record)

    /// Clamps the parameters into their allowed ranges. Used on a schedule read from another person's zone.
    func validated() -> Schedule {
        switch self {
        case .daily: return .daily
        case .weekdays(let set):
            let clean = set.filter { (1...7).contains($0) }
            return clean.isEmpty ? .daily : .weekdays(clean)
        case .timesPerPeriod(let p, let n):
            return .timesPerPeriod(p, min(max(n, 1), Schedule.maxTimes(p)))
        case .everyNDays(let n, let start):
            return .everyNDays(n: min(max(n, Schedule.minEveryN), Schedule.maxEveryN), start: start)
        }
    }

    // MARK: Codable (tagged, with a legacy-safe default handled by the container)

    private enum CodingKeys: String, CodingKey { case type, days, times, period, n, start }
    private enum Tag: String, Codable { case daily, weekdays, timesPerWeek, timesPerPeriod, everyNDays }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .daily:
            try c.encode(Tag.daily, forKey: .type)
        case .weekdays(let set):
            try c.encode(Tag.weekdays, forKey: .type)
            try c.encode(set.sorted(), forKey: .days)
        case .timesPerPeriod(let p, let n):
            try c.encode(Tag.timesPerPeriod, forKey: .type)
            try c.encode(p, forKey: .period)
            try c.encode(n, forKey: .times)
        case .everyNDays(let n, let start):
            try c.encode(Tag.everyNDays, forKey: .type)
            try c.encode(n, forKey: .n)
            try c.encode(start, forKey: .start)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A record with no type (older than schedules) decodes as every day.
        let tag = (try? c.decode(Tag.self, forKey: .type)) ?? .daily
        switch tag {
        case .daily: self = .daily
        case .weekdays: self = .weekdays(Set(try c.decodeIfPresent([Int].self, forKey: .days) ?? []))
        case .timesPerWeek:           // the old single-period tag
            self = .timesPerPeriod(.week, try c.decodeIfPresent(Int.self, forKey: .times) ?? 1)
        case .timesPerPeriod:
            let p = (try? c.decode(Period.self, forKey: .period)) ?? .week
            self = .timesPerPeriod(p, try c.decodeIfPresent(Int.self, forKey: .times) ?? 1)
        case .everyNDays:
            let n = try c.decodeIfPresent(Int.self, forKey: .n) ?? 1
            let start = try c.decode(LocalDay.self, forKey: .start)
            self = .everyNDays(n: n, start: start)
        }
        self = self.validated()
    }
}

/// Streaks from a schedule. Day-based types (daily/weekdays/every-N) reuse `DayStreak` by treating every non-due day
/// as "skipped". Times-per-period counts completed periods (weeks, months or years) in a row.
enum ScheduleStreak {
    // MARK: Day-based

    static func dayBased(_ schedule: Schedule, success: Set<LocalDay>, today: LocalDay,
                         firstDay: LocalDay?, skipped: Set<LocalDay> = []) -> Int {
        let nonDue = notDueDays(schedule, from: firstDay, to: today)
        let dueSuccess = success.subtracting(nonDue)
        return DayStreak.current(dueSuccess, today: today, skipped: skipped.union(nonDue))
    }

    static func dayBasedBest(_ schedule: Schedule, success: Set<LocalDay>, today: LocalDay,
                             firstDay: LocalDay?, skipped: Set<LocalDay> = []) -> Int {
        let nonDue = notDueDays(schedule, from: firstDay, to: today)
        let dueSuccess = success.subtracting(nonDue)
        return DayStreak.best(dueSuccess, skipped: skipped.union(nonDue))
    }

    private static func notDueDays(_ schedule: Schedule, from: LocalDay?, to: LocalDay) -> Set<LocalDay> {
        guard let from else { return [] }
        var result = Set<LocalDay>()
        var d = from
        while d <= to {
            if !schedule.isDue(d) { result.insert(d) }
            d = d.adding(1)
        }
        return result
    }

    // MARK: Times-per-period (week / month / year)

    /// How many successes fall in the period containing `anyDayInPeriod`.
    static func countInPeriod(_ p: Period, success: Set<LocalDay>, anyDayInPeriod day: LocalDay, firstWeekday: Int) -> Int {
        let start = Schedule.periodStart(p, of: day, firstWeekday: firstWeekday)
        let end = Schedule.periodEnd(p, of: day, firstWeekday: firstWeekday)
        var count = 0, d = start
        while d <= end { if success.contains(d) { count += 1 }; d = d.adding(1) }
        return count
    }

    /// Whether a period's target is met, allowing an excused-day discount (target lowered by the excused days in the
    /// period, never below 1).
    static func periodMet(_ p: Period, target: Int, success: Set<LocalDay>, anyDayInPeriod day: LocalDay,
                          firstWeekday: Int, excused: Set<LocalDay> = [], saved: Set<LocalDay> = []) -> Bool {
        let start = Schedule.periodStart(p, of: day, firstWeekday: firstWeekday)
        let end = Schedule.periodEnd(p, of: day, firstWeekday: firstWeekday)
        // A streak save covers one whole missed period: any saved day in it counts the period as met.
        if saved.contains(where: { $0 >= start && $0 <= end }) { return true }
        let excusedInPeriod = excused.filter { $0 >= start && $0 <= end }.count
        let effective = max(1, target - excusedInPeriod)
        return countInPeriod(p, success: success, anyDayInPeriod: day, firstWeekday: firstWeekday) >= effective
    }

    /// Current period streak ending at today's period. The current period counts only once its target is met
    /// (an unfinished current period does not break the run).
    static func periods(_ p: Period, target: Int, success: Set<LocalDay>, today: LocalDay, firstWeekday: Int,
                        firstDay: LocalDay?, excused: Set<LocalDay> = [], saved: Set<LocalDay> = []) -> Int {
        guard let firstDay, target >= 1 else { return 0 }
        let firstStart = Schedule.periodStart(p, of: firstDay, firstWeekday: firstWeekday)
        var cursor = today
        if !periodMet(p, target: target, success: success, anyDayInPeriod: cursor, firstWeekday: firstWeekday, excused: excused, saved: saved) {
            cursor = Schedule.periodStart(p, of: cursor, firstWeekday: firstWeekday).adding(-1)   // step to the previous period
        }
        var count = 0
        while Schedule.periodStart(p, of: cursor, firstWeekday: firstWeekday) >= firstStart {
            if periodMet(p, target: target, success: success, anyDayInPeriod: cursor, firstWeekday: firstWeekday, excused: excused, saved: saved) {
                count += 1
            } else { break }
            cursor = Schedule.periodStart(p, of: cursor, firstWeekday: firstWeekday).adding(-1)
        }
        return count
    }

    static func periodsBest(_ p: Period, target: Int, success: Set<LocalDay>, today: LocalDay, firstWeekday: Int,
                            firstDay: LocalDay?, excused: Set<LocalDay> = [], saved: Set<LocalDay> = []) -> Int {
        guard let firstDay, target >= 1 else { return 0 }
        var cursor = Schedule.periodStart(p, of: firstDay, firstWeekday: firstWeekday)
        let lastStart = Schedule.periodStart(p, of: today, firstWeekday: firstWeekday)
        var best = 0, run = 0
        while cursor <= lastStart {
            let met = periodMet(p, target: target, success: success, anyDayInPeriod: cursor, firstWeekday: firstWeekday, excused: excused, saved: saved)
            if met {
                run += 1; best = max(best, run)
            } else if cursor == lastStart {
                // The current period is not over: an unmet target neither breaks nor adds.
            } else {
                run = 0
            }
            cursor = Schedule.nextPeriodStart(p, of: cursor, firstWeekday: firstWeekday)
        }
        return best
    }

    /// Completed periods in a row ending at and including the period containing `endDay`. Used by the missed-period
    /// prompt to report the streak lost.
    static func periodsEndingAt(_ p: Period, target: Int, success: Set<LocalDay>, endDay: LocalDay,
                                firstWeekday: Int, firstDay: LocalDay?, excused: Set<LocalDay> = [], saved: Set<LocalDay> = []) -> Int {
        guard let firstDay, target >= 1 else { return 0 }
        let firstStart = Schedule.periodStart(p, of: firstDay, firstWeekday: firstWeekday)
        var cursor = endDay
        var count = 0
        while Schedule.periodStart(p, of: cursor, firstWeekday: firstWeekday) >= firstStart {
            if periodMet(p, target: target, success: success, anyDayInPeriod: cursor, firstWeekday: firstWeekday, excused: excused, saved: saved) {
                count += 1
            } else { break }
            cursor = Schedule.periodStart(p, of: cursor, firstWeekday: firstWeekday).adding(-1)
        }
        return count
    }
}
