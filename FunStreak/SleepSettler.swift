import Foundation

struct SleepSettings: Codable, Equatable, Hashable {
    var bedtimeMinutes = 23 * 60   // minutes after midnight; before noon means after midnight (e.g. 00:30)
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

/// Pure rules for settling a night. A night is named by the evening it starts (`NightKey`).
struct SleepSettler {
    var calendar: Calendar = .current

    /// The real bedtime of a night. A bedtime before noon (for example 00:30) is after midnight, on the next date.
    func bedtime(night: Date, settings: SleepSettings) -> Date {
        let evening = calendar.startOfDay(for: night)
        let day = settings.bedtimeMinutes < 12 * 60 ? calendar.date(byAdding: .day, value: 1, to: evening)! : evening
        return calendar.date(bySettingHour: settings.bedtimeMinutes / 60, minute: settings.bedtimeMinutes % 60,
                             second: 0, of: day)!
    }

    /// First wake time after that night's bedtime. Uses real clock times, so a DST night is 7h or 9h long.
    func settleTime(night: Date, settings: SleepSettings) -> Date {
        calendar.nextDate(after: bedtime(night: night, settings: settings),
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

/// A group's "latest bedtime" rule. Times after midnight count as later than evening times.
enum BedtimeRule {
    /// The latest rule a group may set: 03:00.
    static let latestAllowedMinutes = 3 * 60

    /// Minutes on an evening scale: 22:00 = 1320, 00:30 = 1470, 03:00 = 1620.
    static func eveningMinutes(_ minutes: Int) -> Int { minutes < 12 * 60 ? minutes + 24 * 60 : minutes }

    /// Whether a group may use this as its latest bedtime (any evening time up to 03:00).
    static func isValidRule(_ latest: Int) -> Bool { eveningMinutes(latest) <= eveningMinutes(latestAllowedMinutes) }

    static func allows(bedtime: Int, latest: Int) -> Bool { eveningMinutes(bedtime) <= eveningMinutes(latest) }

    /// The strictest rule among the groups a habit is linked to, with the group that set it.
    static func strictest(_ rules: [(group: String, latest: Int)]) -> (group: String, latest: Int)? {
        rules.min { eveningMinutes($0.latest) < eveningMinutes($1.latest) }
    }
}
