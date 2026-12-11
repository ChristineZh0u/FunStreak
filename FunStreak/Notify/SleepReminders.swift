import Foundation

/// Local reminders for sleep habits. Pure: a habit's own settings and each night's state in, fire dates out. The app
/// replaces every pending sleep reminder with this plan whenever something changes (app opened, a check-in, a habit
/// edit, the switch), so an edited bedtime is followed at once (D2) and a tap removes that night's reminders.
enum SleepReminders {
    enum Kind: String, Equatable { case bedtime, atRisk, morning }

    struct Reminder: Equatable {
        var kind: Kind
        var habitID: UUID
        var night: LocalDay
        var fireAt: Date
        var id: String { "\(prefix)\(kind.rawValue)-\(habitID.uuidString)-\(night)" }
    }

    struct Night: Equatable {
        var due = true
        var onBreak = false
        /// "Going to bed" was tapped for this night.
        var tapped = false
        /// The night is settled (passed or failed) on this phone.
        var settled = false
    }

    static let prefix = "sleep-"
    /// (1) "Bedtime soon": this long before the person's own bedtime.
    static let bedtimeLead: TimeInterval = 30 * 60
    /// (2) "Streak about to end": at the person's own bedtime when the night is still not tapped. A sleep night has no
    /// midnight deadline (a tap counts until the wake time), so the ⌛ window cannot be used as is: the bedtime is the
    /// moment the night is really at risk.
    /// (3) "Open the app so last night counts": this long after the wake time, for a shared habit whose night still
    /// waits for the phone check.
    static let morningDelay: TimeInterval = 30 * 60
    /// Nights planned ahead (iOS keeps at most 64 pending; 3 kinds x 7 nights per habit stays well under for a few habits).
    static let nightsAhead = 7

    /// - streak: the habit's current streak (no at-risk reminder without one).
    /// - shared: the habit counts for a group (the morning reminder is only needed then).
    static func plan(habitID: UUID, settings: SleepSettings, streak: Int, shared: Bool, now: Date, calendar: Calendar,
                     night: (LocalDay) -> Night) -> [Reminder] {
        let settler = SleepSettler(calendar: calendar)
        let tz = calendar.timeZone
        let tonight = NightKey.night(for: now, in: tz)
        var out: [Reminder] = []
        // Last night first: its morning reminder may still be ahead.
        for n in (-1..<nightsAhead).map({ tonight.adding($0) }) {
            let state = night(n)
            guard state.due, !state.onBreak else { continue }
            let start = n.start(in: tz)
            let bed = settler.bedtime(night: start, settings: settings)
            if !state.tapped {
                let soon = bed.addingTimeInterval(-bedtimeLead)
                if soon > now { out.append(Reminder(kind: .bedtime, habitID: habitID, night: n, fireAt: soon)) }
                if streak >= 1, bed > now { out.append(Reminder(kind: .atRisk, habitID: habitID, night: n, fireAt: bed)) }
            } else if shared, !state.settled {
                let morning = settler.settleTime(night: start, settings: settings).addingTimeInterval(morningDelay)
                if morning > now { out.append(Reminder(kind: .morning, habitID: habitID, night: n, fireAt: morning)) }
            }
        }
        return out.sorted { $0.fireAt < $1.fireAt }
    }
}
