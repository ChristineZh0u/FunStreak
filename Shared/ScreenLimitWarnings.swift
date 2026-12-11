import Foundation

/// Screen Time limit warnings (local notifications posted by the Screen Time extension). The app writes what the
/// extension needs into the App Group: the switch, the texts in the app's language, and the days to stay quiet (breaks).
/// The extension decides with `shouldPost`. Pure parts are here so they are tested in the app's unit tests.
enum ScreenLimitWarnings {
    enum Kind: String { case warn, over }

    /// The first warning at this share of the limit (12 of 15 min).
    static let warnShare = 0.8
    /// The DeviceActivity event names (the "over" one already existed).
    static let warnEvent = "warn"
    static let overEvent = "over"

    /// Minutes for the first warning, or nil when the limit is too short for one before the limit itself.
    static func warnMinutes(_ limitMinutes: Int) -> Int? {
        let m = Int((Double(limitMinutes) * warnShare).rounded(.down))
        return m >= 1 && m < limitMinutes ? m : nil
    }

    /// What the app hands the extension for one habit.
    struct Config: Codable, Equatable {
        var enabled: Bool
        var warnTitle: String
        var warnBody: String
        var overTitle: String
        var overBody: String
        /// Break days (and any other day the habit is not judged): no warning.
        var quietDays: [LocalDay]
    }

    /// Post at most one warning of each kind per day, never on a quiet day, never with the switch off, and no "nearly"
    /// once the limit was already reached that day.
    static func shouldPost(_ kind: Kind, day: LocalDay, config: Config?, alreadyPosted: Set<String>, overDay: Bool) -> Bool {
        guard let c = config, c.enabled, !c.quietDays.contains(day) else { return false }
        if alreadyPosted.contains(postedKey(kind, day)) { return false }
        if kind == .warn && overDay { return false }
        return true
    }

    static func postedKey(_ kind: Kind, _ day: LocalDay) -> String { "\(kind.rawValue)|\(day)" }

    // MARK: App Group

    private static var defaults: UserDefaults? { UserDefaults(suiteName: AppGroupNightStore.groupID) }
    private static func configKey(_ habit: UUID) -> String { "limitWarnConfig.\(habit.uuidString)" }
    private static func postedListKey(_ habit: UUID) -> String { "limitWarnPosted.\(habit.uuidString)" }

    static func save(_ c: Config, habit: UUID) { defaults?.set(try? JSONEncoder().encode(c), forKey: configKey(habit)) }
    static func load(habit: UUID) -> Config? {
        defaults?.data(forKey: configKey(habit)).flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
    }
    static func remove(habit: UUID) { defaults?.removeObject(forKey: configKey(habit)); defaults?.removeObject(forKey: postedListKey(habit)) }

    static func posted(habit: UUID) -> Set<String> { Set(defaults?.stringArray(forKey: postedListKey(habit)) ?? []) }
    static func markPosted(_ kind: Kind, day: LocalDay, habit: UUID) {
        var list = defaults?.stringArray(forKey: postedListKey(habit)) ?? []
        list.append(postedKey(kind, day))
        defaults?.set(Array(list.suffix(20)), forKey: postedListKey(habit))       // a few days is enough
    }
}
