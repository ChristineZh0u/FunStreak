import Foundation

/// What the Screen Time extension tells the app about a daily-limit habit (docs/SCREEN_LIMIT_PLAN.md). The app never
/// learns which apps or how long, only "the monitor ran for this day" and "the limit was reached at this time".
protocol ScreenLimitStore {
    func startedDays(habit: UUID) -> Set<LocalDay>
    func overAt(habit: UUID) -> [LocalDay: Date]
    /// The day the running interval belongs to (written at `intervalDidStart`), so a late callback names the right day.
    func currentDay(habit: UUID) -> LocalDay?
    func markStarted(_ day: LocalDay, habit: UUID)
    func markOver(_ day: LocalDay, at: Date, habit: UUID)
}

/// Shared between the app and the extension through the App Group.
struct AppGroupScreenLimitStore: ScreenLimitStore {
    // shortcut: keeps the newest 60 days per habit; older days the app never settled become paused, not passed.
    private static let keep = 60
    /// Nil when the App Group cannot be opened: then nothing is recorded, and the app shows days as paused (never passed).
    private var defaults: UserDefaults? { UserDefaults(suiteName: AppGroupNightStore.groupID) }

    private func days(_ key: String) -> [String] { defaults?.stringArray(forKey: key) ?? [] }

    func startedDays(habit: UUID) -> Set<LocalDay> { Set(days("limitStarted.\(habit.uuidString)").compactMap(LocalDay.init)) }

    func overAt(habit: UUID) -> [LocalDay: Date] {
        let raw = defaults?.dictionary(forKey: "limitOver.\(habit.uuidString)") as? [String: Double] ?? [:]
        var out: [LocalDay: Date] = [:]
        for (k, v) in raw { if let d = LocalDay(k) { out[d] = Date(timeIntervalSince1970: v) } }
        return out
    }

    func currentDay(habit: UUID) -> LocalDay? { defaults?.string(forKey: "limitCurrentDay.\(habit.uuidString)").flatMap(LocalDay.init) }

    func markStarted(_ day: LocalDay, habit: UUID) {
        let key = "limitStarted.\(habit.uuidString)"
        var list = days(key)
        if !list.contains(day.description) { list.append(day.description) }
        defaults?.set(Array(list.sorted().suffix(Self.keep)), forKey: key)
        defaults?.set(day.description, forKey: "limitCurrentDay.\(habit.uuidString)")
    }

    func markOver(_ day: LocalDay, at: Date, habit: UUID) {
        let key = "limitOver.\(habit.uuidString)"
        var raw = defaults?.dictionary(forKey: key) as? [String: Double] ?? [:]
        if raw[day.description] == nil { raw[day.description] = at.timeIntervalSince1970 }   // the first time counts
        let kept = raw.keys.sorted().suffix(Self.keep)
        defaults?.set(raw.filter { kept.contains($0.key) }, forKey: key)
    }
}

final class InMemoryScreenLimitStore: ScreenLimitStore {
    var started: [UUID: Set<LocalDay>] = [:]
    var over: [UUID: [LocalDay: Date]] = [:]
    var current: [UUID: LocalDay] = [:]
    func startedDays(habit: UUID) -> Set<LocalDay> { started[habit] ?? [] }
    func overAt(habit: UUID) -> [LocalDay: Date] { over[habit] ?? [:] }
    func currentDay(habit: UUID) -> LocalDay? { current[habit] }
    func markStarted(_ day: LocalDay, habit: UUID) { started[habit, default: []].insert(day); current[habit] = day }
    func markOver(_ day: LocalDay, at: Date, habit: UUID) { if over[habit]?[day] == nil { over[habit, default: [:]][day] = at } }
}
