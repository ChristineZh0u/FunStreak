import DeviceActivity
import Foundation
import UserNotifications

/// Runs in the background while the phone is in a sleep habit's bedtime window, and through a Screen Time limit habit's day.
/// It records "limit reached" and "night ended" for that habit into the App Group, writes the moment the fire went out
/// (`FireViolations`), and posts the local notes the app prepared (`ScreenLimitWarnings`). It never calls the network.
class FunStreakMonitor: DeviceActivityMonitor {
    private let store = AppGroupNightStore()
    private let limits = AppGroupScreenLimitStore()
    private let fires = FireViolations()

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
    private var nightKey: LocalDay { NightKey.night(for: Date()) }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        let now = Date()
        if activity.rawValue.hasPrefix("test.") {                           // "Test the alert": changes nothing, only says it works
            let t = ScreenLimitWarnings.testText()
            post(title: t.title, body: t.body, id: "fire-test-\(activity.rawValue)")
            return
        }
        if let id = limitHabit(activity) {
            // The day of the running interval (a callback delivered after 04:00 for use before it names the right day).
            let day = limits.currentDay(habit: id) ?? DayClock.day(for: now.addingTimeInterval(-5 * 60))
            if event.rawValue == ScreenLimitWarnings.warnEvent {
                note(.warn, day: day, habit: id, over: limits.overAt(habit: id)[day] != nil)
                return
            }
            let wasOver = limits.overAt(habit: id)[day] != nil
            limits.markOver(day, at: now, habit: id)
            fires.record(day, at: now, habit: id)                          // the app plays the dying fire on its next open
            if !wasOver { note(.over, day: day, habit: id, over: false) }
            return
        }
        guard let id = habitID(activity) else { return }
        if event.rawValue == ScreenLimitWarnings.phoneWarnEvent {
            note(.warn, day: nightKey, habit: id, over: store.failedNights(habit: id).contains(night()))
            return
        }
        let wasFailed = store.failedNights(habit: id).contains(night())
        store.markFailed(night(), habit: id)
        fires.record(nightKey, at: now, habit: id)
        if !wasFailed { note(.over, day: nightKey, habit: id, over: false) }
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        guard let id = habitID(activity) else { return }
        store.markEnded(night(), habit: id)
        // The morning note: the phone check is over, so the result is known.
        let key = nightKey
        let failed = store.failedNights(habit: id).contains(night())
        guard let text = ScreenLimitWarnings.morningNote(night: key, config: ScreenLimitWarnings.load(habit: id), failed: failed,
                                                         alreadyPosted: ScreenLimitWarnings.posted(habit: id)) else { return }
        ScreenLimitWarnings.markPosted(.result, day: key, habit: id)
        post(title: text.title, body: text.body, id: "fire-result-\(id.uuidString)-\(key)")
    }

    /// A local note from the texts the app wrote (in the app's language). Nothing when the switch is off, on a break day, twice
    /// the same day, for a fire that was never lit, or "nearly" after the limit was already reached.
    private func note(_ kind: ScreenLimitWarnings.Kind, day: LocalDay, habit: UUID, over: Bool) {
        let config = ScreenLimitWarnings.load(habit: habit)
        guard ScreenLimitWarnings.shouldPost(kind, day: day, config: config, alreadyPosted: ScreenLimitWarnings.posted(habit: habit), overDay: over),
              let c = config else { return }
        ScreenLimitWarnings.markPosted(kind, day: day, habit: habit)
        post(title: kind == .warn ? c.warnTitle : c.overTitle, body: kind == .warn ? c.warnBody : c.overBody,
             id: "fire-\(kind.rawValue)-\(habit.uuidString)-\(day)")
    }

    private func post(title: String, body: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
