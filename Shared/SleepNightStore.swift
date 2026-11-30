import Foundation

/// Local-calendar day as text ("2026-03-07"). Text keys do not shift with time zones or DST.
enum DayKey {
    static func string(_ day: Date, calendar: Calendar = .current) -> String {
        LocalDay(day, in: calendar.timeZone).description
    }

    static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        LocalDay(key)?.start(in: calendar.timeZone)
    }
}

/// What the Screen Time extension tells the app, per sleep habit. A night is named by the evening it starts (`NightKey`).
/// The app never learns which apps were used, only that the usage limit was hit.
protocol SleepNightStore {
    func failedNights(habit: UUID) -> Set<Date>
    func endedNights(habit: UUID) -> Set<Date>
    func markFailed(_ night: Date, habit: UUID)
    func markEnded(_ night: Date, habit: UUID)
}

/// Shared between the app and the extension through the App Group.
struct AppGroupNightStore: SleepNightStore {
    static let groupID = "group.com.christinezhou.funstreak"
    // shortcut: keeps the newest 60 nights per habit, enough for any streak check that can still change.
    private static let keep = 60

    var calendar: Calendar = .current
    private var defaults: UserDefaults { UserDefaults(suiteName: Self.groupID) ?? .standard }

    private func read(_ key: String) -> [String] { defaults.stringArray(forKey: key) ?? [] }

    private func add(_ night: Date, to key: String) {
        var keys = read(key)
        let k = DayKey.string(night, calendar: calendar)
        if !keys.contains(k) { keys.append(k) }
        defaults.set(Array(keys.sorted().suffix(Self.keep)), forKey: key)
    }

    private func dates(_ key: String) -> Set<Date> { Set(read(key).compactMap { DayKey.date($0, calendar: calendar) }) }

    // Before M1 one list was kept for the whole device. Those old nights still apply to every sleep habit.
    func failedNights(habit: UUID) -> Set<Date> { dates("failedNights.\(habit.uuidString)").union(dates("failedNights")) }
    func endedNights(habit: UUID) -> Set<Date> { dates("endedNights.\(habit.uuidString)").union(dates("endedNights")) }
    func markFailed(_ night: Date, habit: UUID) { add(night, to: "failedNights.\(habit.uuidString)") }
    func markEnded(_ night: Date, habit: UUID) { add(night, to: "endedNights.\(habit.uuidString)") }
}

final class InMemoryNightStore: SleepNightStore {
    private var failed: [UUID: Set<Date>] = [:]
    private var ended: [UUID: Set<Date>] = [:]
    func failedNights(habit: UUID) -> Set<Date> { failed[habit] ?? [] }
    func endedNights(habit: UUID) -> Set<Date> { ended[habit] ?? [] }
    func markFailed(_ night: Date, habit: UUID) { failed[habit, default: []].insert(night) }
    func markEnded(_ night: Date, habit: UUID) { ended[habit, default: []].insert(night) }
}
