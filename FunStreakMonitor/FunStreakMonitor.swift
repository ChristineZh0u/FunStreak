import DeviceActivity
import Foundation

/// Runs in the background while the phone is in a sleep habit's bedtime window.
/// It only records "limit reached" and "night ended" for that habit into the App Group. It never calls the network.
class FunStreakMonitor: DeviceActivityMonitor {
    private let store = AppGroupNightStore()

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
        guard let id = habitID(activity) else { return }
        store.markFailed(night(), habit: id)
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        guard let id = habitID(activity) else { return }
        store.markEnded(night(), habit: id)
    }
}
