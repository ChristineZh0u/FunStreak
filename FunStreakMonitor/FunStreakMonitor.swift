import DeviceActivity
import Foundation

/// Runs in the background while the phone is in its bedtime window.
/// It only records "limit reached" and "night ended" into the App Group.
class FunStreakMonitor: DeviceActivityMonitor {
    private let store = AppGroupNightStore()
    private var calendar: Calendar { .current }

    /// The night is named by the day bedtime started, so after midnight it is still yesterday.
    private func night() -> Date {
        if let current = store.currentNight { return current }
        let now = Date()
        let today = calendar.startOfDay(for: now)
        // shortcut: without a recorded start, treat the morning hours (before noon) as the previous night.
        return calendar.component(.hour, from: now) < 12 ? calendar.date(byAdding: .day, value: -1, to: today)! : today
    }

    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        store.beginNight(calendar.startOfDay(for: Date()))
    }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        store.markFailed(night())
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        store.markEnded(night())
    }
}
