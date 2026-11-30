import DeviceActivity
import FamilyControls
import Foundation

/// The app side of Screen Time. Kept behind a protocol so tests and the Simulator need no entitlement.
protocol ScreenTimeMonitoring {
    var isAuthorized: Bool { get }
    func requestAuthorization() async throws
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws
    func stopMonitoring(habitID: Habit.ID)
}

struct DeviceActivityScreenTime: ScreenTimeMonitoring {
    var isAuthorized: Bool { AuthorizationCenter.shared.authorizationStatus == .approved }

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
        let event = DeviceActivityEvent(applications: selection.applicationTokens,
                                        categories: selection.categoryTokens,
                                        webDomains: selection.webDomainTokens,
                                        threshold: DateComponents(minute: settings.thresholdMinutes))
        try DeviceActivityCenter().startMonitoring(name(habitID), during: schedule,
                                                   events: [DeviceActivityEvent.Name("phoneUsed"): event])
    }

    func stopMonitoring(habitID: Habit.ID) {
        DeviceActivityCenter().stopMonitoring([name(habitID)])
    }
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
            .flatMap { try? JSONDecoder().decode(FamilyActivitySelection.self, from: $0) } ?? FamilyActivitySelection()
    }

    static func save(_ selection: FamilyActivitySelection, for id: Habit.ID) {
        UserDefaults.standard.set(try? JSONEncoder().encode(selection), forKey: key(id))
    }

    static func remove(_ id: Habit.ID) { UserDefaults.standard.removeObject(forKey: key(id)) }
}
