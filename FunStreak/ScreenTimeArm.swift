import Foundation

/// What a habit's Screen Time check should have registered with iOS: the schedule and its events. The app builds the real
/// DeviceActivity schedule from this, and compares it with what iOS reports, so a check that is missing or out of date
/// (an older build without the 80% warning, a bedtime edited elsewhere) is registered again on the next open.
enum ScreenTimeArm {
    struct Plan: Equatable {
        /// Seconds after midnight.
        var start: Int
        var end: Int
        var repeats: Bool
        /// Event name -> threshold in seconds of use.
        var events: [String: Int]
    }

    static func sleep(_ s: SleepSettings) -> Plan {
        var events = [ScreenLimitWarnings.phoneUsedEvent: s.thresholdMinutes * 60]
        if let warn = ScreenLimitWarnings.warnMinutes(s.thresholdMinutes) { events[ScreenLimitWarnings.phoneWarnEvent] = warn * 60 }
        return Plan(start: s.bedtimeMinutes * 60, end: s.wakeMinutes * 60, repeats: true, events: events)
    }

    /// The app's day, 04:00 to 03:59:59. The limit event is the limit plus one second, so exactly the limit still passes.
    static func limit(_ minutes: Int) -> Plan {
        var events = [ScreenLimitWarnings.overEvent: minutes * 60 + 1]
        if let warn = ScreenLimitWarnings.warnMinutes(minutes) { events[ScreenLimitWarnings.warnEvent] = warn * 60 }
        return Plan(start: DayClock.startHour * 3600, end: DayClock.startHour * 3600 - 1, repeats: true, events: events)
    }

    /// "Test the alert": from now for 15 minutes (the shortest interval iOS allows), one event after 1 minute of use.
    static let testMinutes = 1
    static let testWindowMinutes = 16          // 15 is the minimum; one more so a start in the past minute is never too short
    static func test(now: Date, calendar: Calendar = .current) -> Plan {
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let start = ((c.hour ?? 0) * 60 + (c.minute ?? 0)) * 60
        return Plan(start: start, end: (start + testWindowMinutes * 60) % 86_400, repeats: false,
                    events: [ScreenLimitWarnings.testEvent: testMinutes * 60])
    }

    static func components(_ seconds: Int) -> DateComponents {
        DateComponents(hour: seconds / 3600, minute: seconds % 3600 / 60, second: seconds % 60)
    }

    static func seconds(_ c: DateComponents) -> Int { (c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60 + (c.second ?? 0) }

    /// Whether the check must be registered again: nothing registered, or a schedule or event that differs. `lastArmed` is
    /// the plan this app registered last and when: the same plan again within a day is not repeated, so a reading that never
    /// matches (an iOS quirk) cannot reset the night's count on every open.
    static func needsRearm(expected: Plan, registered: Plan?, lastArmed: (plan: String, at: Date)? = nil, now: Date = Date()) -> Bool {
        guard registered != expected else { return false }
        if let last = lastArmed, last.plan == key(expected), now.timeIntervalSince(last.at) < 20 * 3600 { return false }
        return true
    }

    static func key(_ p: Plan) -> String {
        "\(p.start)-\(p.end)-\(p.repeats)-" + p.events.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    private static func armedKey(_ id: UUID) -> String { "screenTimeArmed.\(id.uuidString)" }
    static func lastArmed(_ id: UUID, defaults: UserDefaults = .standard) -> (plan: String, at: Date)? {
        guard let plan = defaults.string(forKey: armedKey(id) + ".plan"), let at = defaults.object(forKey: armedKey(id) + ".at") as? Date else { return nil }
        return (plan, at)
    }
    static func noteArmed(_ id: UUID, plan: Plan, at: Date, defaults: UserDefaults = .standard) {
        defaults.set(key(plan), forKey: armedKey(id) + ".plan")
        defaults.set(at, forKey: armedKey(id) + ".at")
    }

    /// Why a habit's check is (not) running, for the line in the habit editor.
    enum Status: Equatable {
        case on(chosen: Int, limitMinutes: Int)
        case noAccess
        case noApps
        case notRegistered
    }

    static func status(authorized: Bool, chosen: Int, registered: Bool, limitMinutes: Int) -> Status {
        if !authorized { return .noAccess }
        if chosen == 0 { return .noApps }
        if !registered { return .notRegistered }
        return .on(chosen: chosen, limitMinutes: limitMinutes)
    }

    static func text(_ s: Status) -> String {
        switch s {
        case .on(let n, let m): tr("Screen Time check: on. Watching \(String(n)) chosen, limit \(String(m)) min.")
        case .noAccess: tr("Screen Time check: off. Screen Time access is off.")
        case .noApps: tr("Screen Time check: off. No apps chosen.")
        case .notRegistered: tr("Screen Time check: off. It starts when you save the habit.")
        }
    }
}
