import Foundation

struct SleepSettings: Codable, Equatable, Hashable {
    var bedtimeMinutes = 23 * 60   // minutes after midnight
    var wakeMinutes = 7 * 60
    var thresholdMinutes = 10      // phone use allowed after bedtime: 5, 10 or 15

    static let thresholdChoices = [5, 10, 15]
}

enum SleepOutcome: Equatable {
    case notCheckedIn   // no "going to bed" tap
    case pending        // tapped, but the night is not settled yet (before wake time, or no data)
    case passed         // night ended with no phone use
    case failed         // phone use reached the limit after bedtime
}

/// Pure rules for settling a night. A night is named by the day its bedtime started.
struct SleepSettler {
    var calendar: Calendar = .current

    /// First wake time after that night's bedtime. Uses real clock times, so a DST night is 7h or 9h long.
    // shortcut: bedtime is assumed to be before midnight (the tap day is the night's name).
    func settleTime(night: Date, settings: SleepSettings) -> Date {
        let bed = calendar.date(bySettingHour: settings.bedtimeMinutes / 60, minute: settings.bedtimeMinutes % 60,
                                second: 0, of: calendar.startOfDay(for: night))!
        return calendar.nextDate(after: bed,
                                 matching: DateComponents(hour: settings.wakeMinutes / 60, minute: settings.wakeMinutes % 60),
                                 matchingPolicy: .nextTime)!
    }

    func outcome(night: Date, checkedIn: Bool, settings: SleepSettings,
                 failed: Set<Date>, ended: Set<Date>, now: Date) -> SleepOutcome {
        let night = calendar.startOfDay(for: night)
        guard checkedIn else { return .notCheckedIn }
        if failed.contains(night) { return .failed }
        if ended.contains(night), now >= settleTime(night: night, settings: settings) { return .passed }
        return .pending
    }

    /// Nights that count toward the streak: only settled passes.
    func passedNights(checkIns: some Sequence<Date>, settings: SleepSettings,
                      failed: Set<Date>, ended: Set<Date>, now: Date) -> [Date] {
        Set(checkIns.map { calendar.startOfDay(for: $0) }).filter {
            outcome(night: $0, checkedIn: true, settings: settings, failed: failed, ended: ended, now: now) == .passed
        }
    }
}
