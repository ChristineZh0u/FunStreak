import Foundation

/// A "Screen Time limit" habit: the picked apps, categories and websites together may be used up to `limitMinutes` in one
/// day (04:00 to 04:00). Over that, the day fails. No tap: the phone judges it (docs/SCREEN_LIMIT_PLAN.md).
struct ScreenLimitSettings: Codable, Equatable, Hashable {
    var limitMinutes = 15
    static let choices = [5, 10, 15, 20, 30, 45, 60]
}

/// The verdict for one day. Pure, so every case has a test.
enum ScreenLimitVerdict: Equatable {
    case notTracked     // before the habit's first tracked day
    case pending        // the day is not over and the limit was not reached
    case failed         // the limit was reached (shown at once, even mid-day)
    case paused         // we cannot know (no access, the monitor did not run): neither counts nor breaks
    case passed

    /// - started: days the monitor's interval began (the proof it ran).
    /// - overAt: when the limit event fired, per day. A fire earlier than day start + limit is impossible and dropped
    ///   (iOS 26 sends such "phantom" events).
    /// - paused: days the app saw no Screen Time access, or re-armed without past activity.
    static func day(_ day: LocalDay, now: Date, limitMinutes: Int, trackingFrom: LocalDay?, started: Set<LocalDay>,
                    overAt: [LocalDay: Date], paused: Set<LocalDay>, in tz: TimeZone) -> ScreenLimitVerdict {
        guard let trackingFrom, day >= trackingFrom else { return .notTracked }
        let start = DayClock.start(of: day, in: tz)
        if let at = overAt[day], at >= start.addingTimeInterval(TimeInterval(limitMinutes * 60)) { return .failed }
        if paused.contains(day) { return .paused }
        if now < DayClock.end(of: day, in: tz) { return .pending }
        if !started.contains(day) { return .paused }
        return .passed
    }

    /// The first tracked day for a habit saved at `now`: today when the monitor can count today's earlier use
    /// (iOS 17.4+, `includesPastActivity`), else tomorrow.
    static func trackingFrom(now: Date, in tz: TimeZone, countsPastUse: Bool) -> LocalDay {
        let today = DayClock.day(for: now, in: tz)
        return countsPastUse ? today : today.adding(1)
    }
}

extension Habit {
    /// The phone decides this habit's days (sleep nights, Screen Time limit): no "did you forget?", no streak save on a fail.
    var isPhoneJudged: Bool { sleep != nil || screenLimit != nil }
}

// MARK: - The app side

extension AppModel {
    /// The limit habit's day: always the 4 AM day, the same rule the extension uses (it cannot read `dayStartFrom`).
    var limitToday: LocalDay { DayClock.day(for: currentTime, in: timeZone) }

    func limitVerdict(habit: Habit, day: LocalDay) -> ScreenLimitVerdict { limitVerdict(habit: habit, day: day, in: data) }

    /// `d` is passed in: inside `commit` the model's own `data` is being written and must not be read (exclusive access).
    func limitVerdict(habit: Habit, day: LocalDay, in d: AppData) -> ScreenLimitVerdict {
        guard let s = habit.screenLimit else { return .notTracked }
        let key = habit.id.uuidString
        var paused = Set(d.screenLimitPaused[key] ?? [])
        if !screenTime.isAuthorized && day == limitToday { paused.insert(day) }
        return ScreenLimitVerdict.day(day, now: currentTime, limitMinutes: s.limitMinutes, trackingFrom: d.screenLimitFrom[key],
                                      started: limitStore.startedDays(habit: habit.id), overAt: limitStore.overAt(habit: habit.id),
                                      paused: paused, in: timeZone)
    }

    /// Writes the settled days of every limit habit: passed or failed results; paused days go to the skip list.
    /// From the first tracked day (at most 60 days back) through today (a fail today is written at once).
    func settleScreenLimits(_ d: inout AppData) {
        let today = limitToday
        for habit in d.habits where habit.screenLimit != nil {
            let key = habit.id.uuidString
            guard let from = d.screenLimitFrom[key] else { continue }
            var day = max(from, today.adding(-60))
            while day <= today {
                defer { day = day.adding(1) }
                let has = d.results.contains { $0.habitID == habit.id && $0.memberID == AppData.meID && $0.day == day && $0.settled }
                if has || (d.screenLimitPaused[key] ?? []).contains(day) { continue }
                let v = limitVerdict(habit: habit, day: day, in: d)
                switch v {
                case .passed, .failed:
                    // A planned break excuses the day: no fail is written (the break keeps the streak as a skipped day).
                    if v == .failed && ExceptionRules.excusedDays(d.exceptions, habit: habit.id).contains(day) { continue }
                    d.results.removeAll { $0.habitID == habit.id && $0.memberID == AppData.meID && $0.day == day }
                    var r = DayResult(memberID: AppData.meID, habitID: habit.id, day: day, status: v == .passed ? .passed : .failed,
                                      updatedAt: currentTime, timeZoneID: timeZone.identifier)
                    r.settled = true
                    d.results.append(r)
                case .paused:
                    if day < today { d.screenLimitPaused[key, default: []].append(day) }
                case .pending, .notTracked:
                    break
                }
            }
        }
    }

    /// No access right now: today of every limit habit is paused (never a silent pass), and the card says why.
    func notePausedScreenLimits() {
        guard !screenTime.isAuthorized, data.habits.contains(where: { $0.screenLimit != nil }) else { return }
        let today = limitToday
        commit { d in
            for h in d.habits where h.screenLimit != nil {
                let key = h.id.uuidString
                guard let from = d.screenLimitFrom[key], today >= from, !(d.screenLimitPaused[key] ?? []).contains(today) else { continue }
                d.screenLimitPaused[key, default: []].append(today)
            }
        }
    }

    func pausedLimitDays(_ habit: Habit.ID) -> Set<LocalDay> { Set(data.screenLimitPaused[habit.uuidString] ?? []) }
}
