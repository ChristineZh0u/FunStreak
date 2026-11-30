import Foundation

/// Local-calendar day as text ("2026-03-07"). Text keys do not shift with time zones or DST.
enum DayKey {
    static func string(_ day: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}

/// What the Screen Time extension tells the app. A "night" is named by the day its bedtime started.
/// The app never learns which apps were used, only that the usage limit was hit.
protocol SleepNightStore {
    var failedNights: Set<Date> { get }
    var endedNights: Set<Date> { get }
    var currentNight: Date? { get }
    func beginNight(_ night: Date)
    func markFailed(_ night: Date)
    func markEnded(_ night: Date)
}

/// Shared between the app and the extension through the App Group.
struct AppGroupNightStore: SleepNightStore {
    static let groupID = "group.com.christinezhou.funstreak"
    // shortcut: keeps the newest 60 nights, enough for any streak check that can still change.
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

    var failedNights: Set<Date> { Set(read("failedNights").compactMap { DayKey.date($0, calendar: calendar) }) }
    var endedNights: Set<Date> { Set(read("endedNights").compactMap { DayKey.date($0, calendar: calendar) }) }
    var currentNight: Date? { defaults.string(forKey: "currentNight").flatMap { DayKey.date($0, calendar: calendar) } }

    func beginNight(_ night: Date) { defaults.set(DayKey.string(night, calendar: calendar), forKey: "currentNight") }
    func markFailed(_ night: Date) { add(night, to: "failedNights") }
    func markEnded(_ night: Date) { add(night, to: "endedNights") }
}

final class InMemoryNightStore: SleepNightStore {
    var failedNights = Set<Date>()
    var endedNights = Set<Date>()
    var currentNight: Date?
    func beginNight(_ night: Date) { currentNight = night }
    func markFailed(_ night: Date) { failedNights.insert(night) }
    func markEnded(_ night: Date) { endedNights.insert(night) }
}
