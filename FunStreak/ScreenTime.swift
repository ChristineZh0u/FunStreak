import Foundation
#if !NO_SCREEN_TIME
import DeviceActivity
import FamilyControls
#endif

#if NO_SCREEN_TIME
/// Only for a build compiled with NO_SCREEN_TIME (no target uses it now; Family Controls is on in the TestFlight / App Store build).
/// This stand-in has the same name and shape, so the rest of the app compiles unchanged and finds nothing selected.
struct FamilyActivitySelection: Codable, Equatable {
    var applicationTokens = Set<Int>()
    var categoryTokens = Set<Int>()
    var webDomainTokens = Set<Int>()
}
#endif

/// The app side of Screen Time. Kept behind a protocol so tests and the Simulator need no entitlement.
protocol ScreenTimeMonitoring {
    var isAuthorized: Bool { get }
    /// The person said no (or turned it off in the Settings app later): iOS will not ask again, so the app points to Settings.
    var isDenied: Bool { get }
    func requestAuthorization() async throws
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws
    func stopMonitoring(habitID: Habit.ID)
    /// A Screen Time limit habit: one daily interval 04:00-03:59:59 and one event at the limit. `countPastUse`: today's
    /// earlier use counts (iOS 17.4+). Returns false when it could not count past use (the caller marks today paused).
    func startLimitMonitoring(habitID: Habit.ID, limitMinutes: Int, selection: FamilyActivitySelection, countPastUse: Bool) throws -> Bool
    /// Whether iOS can count use from before the monitor started (iOS 17.4+).
    var countsPastUse: Bool { get }
}

#if NO_SCREEN_TIME
struct DeviceActivityScreenTime: ScreenTimeMonitoring {
    struct Unavailable: Error {}
    var isAuthorized: Bool { false }
    func requestAuthorization() async throws { throw Unavailable() }
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws { throw Unavailable() }
    func stopMonitoring(habitID: Habit.ID) {}
}
#else
struct DeviceActivityScreenTime: ScreenTimeMonitoring {
    var isAuthorized: Bool { AuthorizationCenter.shared.authorizationStatus == .approved }
    var isDenied: Bool { AuthorizationCenter.shared.authorizationStatus == .denied }

    func requestAuthorization() async throws {
        try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
    }

    private func name(_ id: Habit.ID) -> DeviceActivityName { DeviceActivityName("sleep.\(id.uuidString)") }

    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {
        // Bedtime to wake time, every night. The event fires once the chosen apps were used for the limit.
        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: settings.bedtimeMinutes / 60, minute: settings.bedtimeMinutes % 60),
            intervalEnd: DateComponents(hour: settings.wakeMinutes / 60, minute: settings.wakeMinutes % 60),
            repeats: true)
        func event(_ minutes: Int) -> DeviceActivityEvent {
            DeviceActivityEvent(applications: selection.applicationTokens, categories: selection.categoryTokens,
                                webDomains: selection.webDomainTokens, threshold: DateComponents(minute: minutes))
        }
        var events = [DeviceActivityEvent.Name(ScreenLimitWarnings.phoneUsedEvent): event(settings.thresholdMinutes)]
        // "Almost out of time" at 80% of the allowed phone use (4 of 5, 8 of 10, 12 of 15 min). Re-armed with the settings on every save.
        if let warn = ScreenLimitWarnings.warnMinutes(settings.thresholdMinutes) {
            events[DeviceActivityEvent.Name(ScreenLimitWarnings.phoneWarnEvent)] = event(warn)
        }
        try DeviceActivityCenter().startMonitoring(name(habitID), during: schedule, events: events)
    }

    func stopMonitoring(habitID: Habit.ID) {
        DeviceActivityCenter().stopMonitoring([name(habitID), limitName(habitID)])     // either kind; a switch of kind leaves nothing behind
    }

    private func limitName(_ id: Habit.ID) -> DeviceActivityName { DeviceActivityName("limit.\(id.uuidString)") }

    var countsPastUse: Bool { if #available(iOS 17.4, *) { return true } else { return false } }

    func startLimitMonitoring(habitID: Habit.ID, limitMinutes: Int, selection: FamilyActivitySelection, countPastUse: Bool) throws -> Bool {
        // The app's day: 04:00 to 03:59:59 the next morning, every day (an interval may span midnight, like the sleep one).
        let schedule = DeviceActivitySchedule(intervalStart: DateComponents(hour: DayClock.startHour, minute: 0, second: 0),
                                              intervalEnd: DateComponents(hour: DayClock.startHour - 1, minute: 59, second: 59),
                                              repeats: true)
        // shortcut: the threshold is the limit plus one second, so exactly the limit still passes; iOS may only sample by
        // the minute (unverified), then "over 15" means "16 or more".
        func event(_ threshold: DateComponents) -> DeviceActivityEvent {
            if #available(iOS 17.4, *) {
                return DeviceActivityEvent(applications: selection.applicationTokens, categories: selection.categoryTokens,
                                           webDomains: selection.webDomainTokens, threshold: threshold, includesPastActivity: countPastUse)
            }
            return DeviceActivityEvent(applications: selection.applicationTokens, categories: selection.categoryTokens,
                                       webDomains: selection.webDomainTokens, threshold: threshold)
        }
        var counted = false
        if #available(iOS 17.4, *) { counted = countPastUse }
        var events = [DeviceActivityEvent.Name(ScreenLimitWarnings.overEvent): event(DateComponents(minute: limitMinutes, second: 1))]
        // The "nearly there" warning (12 of 15 min). Re-armed with the limit on every save, so a changed limit or app
        // list is followed at once.
        if let warn = ScreenLimitWarnings.warnMinutes(limitMinutes) {
            events[DeviceActivityEvent.Name(ScreenLimitWarnings.warnEvent)] = event(DateComponents(minute: warn))
        }
        try DeviceActivityCenter().startMonitoring(limitName(habitID), during: schedule, events: events)
        return counted || !countPastUse
    }

    /// Stops activities of habits that no longer exist (each app has a small cap on monitored activities).
    func pruneOrphans(keep: Set<Habit.ID>) {
        let names = DeviceActivityCenter().activities.filter { a in
            let raw = a.rawValue
            for prefix in ["sleep.", "limit."] where raw.hasPrefix(prefix) {
                if let id = UUID(uuidString: String(raw.dropFirst(prefix.count))) { return !keep.contains(id) }
            }
            return false
        }
        if !names.isEmpty { DeviceActivityCenter().stopMonitoring(names) }
    }
}

#endif

extension ScreenTimeMonitoring {
    var isDenied: Bool { false }
    var countsPastUse: Bool { true }
    func startLimitMonitoring(habitID: Habit.ID, limitMinutes: Int, selection: FamilyActivitySelection, countPastUse: Bool) throws -> Bool { true }
}

/// Does nothing. Used by tests.
struct NoScreenTime: ScreenTimeMonitoring {
    var isAuthorized: Bool { false }
    func requestAuthorization() async throws {}
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {}
    func stopMonitoring(habitID: Habit.ID) {}
}

/// The apps chosen in the picker, per habit. Stays on this device; the extension does not need it.
enum SelectionStore {
    private static func key(_ id: Habit.ID) -> String { "screenTimeSelection.\(id.uuidString)" }

    static func load(_ id: Habit.ID) -> FamilyActivitySelection {
        UserDefaults.standard.data(forKey: key(id))
            .flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) } ?? FamilyActivitySelection(includeEntireCategory: true)
    }

    static func save(_ selection: FamilyActivitySelection, for id: Habit.ID) {
        UserDefaults.standard.set(try? JSONEncoder().encode(selection), forKey: key(id))
    }

    static func remove(_ id: Habit.ID) { UserDefaults.standard.removeObject(forKey: key(id)) }
}
