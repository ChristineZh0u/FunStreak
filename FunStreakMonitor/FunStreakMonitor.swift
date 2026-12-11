import DeviceActivity
import Foundation
import UserNotifications

/// Runs in the background while the phone is in a sleep habit's bedtime window.
/// It only records "limit reached" and "night ended" for that habit into the App Group. It never calls the network.
class FunStreakMonitor: DeviceActivityMonitor {
    private let store = AppGroupNightStore()
    private let limits = AppGroupScreenLimitStore()

    /// Screen Time limit habits are named "limit.<habit uuid>".
    private func limitHabit(_ activity: DeviceActivityName) -> UUID? {
        let raw = activity.rawValue
        guard raw.hasPrefix("limit.") else { return nil }
        return UUID(uuidString: String(raw.dropFirst("limit.".count)))
    }

    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        // The interval starts at 04:00; a little late is still that day, so read the day a few minutes after "now - 5 min".
        if let id = limitHabit(activity) { limits.markStarted(DayClock.day(for: Date().addingTimeInterval(5 * 60)), habit: id) }
    }

    /// Activities are named "sleep.<habit uuid>" by the app.
    private func habitID(_ activity: DeviceActivityName) -> UUID? {
        let raw = activity.rawValue
        guard raw.hasPrefix("sleep.") else { return nil }
        return UUID(uuidString: String(raw.dropFirst("sleep.".count)))
    }

    /// The night is named by the evening it started, also for bedtimes after midnight.
    private func night() -> Date { NightKey.night(for: Date()).start(in: .current) }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        if let id = limitHabit(activity) {
            // The day of the running interval (a callback delivered after 04:00 for use before it names the right day).
            let now = Date()
            let day = limits.currentDay(habit: id) ?? DayClock.day(for: now.addingTimeInterval(-5 * 60))
            if event.rawValue == ScreenLimitWarnings.warnEvent {
                warn(.warn, day: day, habit: id)
                return
            }
            let wasOver = limits.overAt(habit: id)[day] != nil
            limits.markOver(day, at: now, habit: id)
            if !wasOver { warn(.over, day: day, habit: id) }
            return
        }
        guard let id = habitID(activity) else { return }
        store.markFailed(night(), habit: id)
    }

    /// A local notification with the texts the app wrote (in the app's language). Nothing when the switch is off, on a
    /// break day, twice the same day, or "nearly" after the limit was already reached.
    private func warn(_ kind: ScreenLimitWarnings.Kind, day: LocalDay, habit: UUID) {
        let config = ScreenLimitWarnings.load(habit: habit)
        let over = kind == .warn && limits.overAt(habit: habit)[day] != nil
        guard ScreenLimitWarnings.shouldPost(kind, day: day, config: config, alreadyPosted: ScreenLimitWarnings.posted(habit: habit), overDay: over),
              let c = config else { return }
        ScreenLimitWarnings.markPosted(kind, day: day, habit: habit)
        let content = UNMutableNotificationContent()
        content.title = kind == .warn ? c.warnTitle : c.overTitle
        content.body = kind == .warn ? c.warnBody : c.overBody
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "limit-\(kind.rawValue)-\(habit.uuidString)-\(day)",
                                                                     content: content, trigger: nil))
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        guard let id = habitID(activity) else { return }
        store.markEnded(night(), habit: id)
    }
}
