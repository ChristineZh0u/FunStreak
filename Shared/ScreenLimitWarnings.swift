import Foundation

/// Screen Time limit warnings (local notifications posted by the Screen Time extension). The app writes what the
/// extension needs into the App Group: the switch, the texts in the app's language, and the days to stay quiet (breaks).
/// The extension decides with `shouldPost`. Pure parts are here so they are tested in the app's unit tests.
enum ScreenLimitWarnings {
    /// `warn`: nearly out of time. `over`: the limit passed, the fire went out. `result`: the morning note for a sleep night.
    enum Kind: String { case warn, over, result }

    /// The first warning at this share of the limit (12 of 15 min).
    static let warnShare = 0.8
    /// The DeviceActivity event names (the "over" one already existed).
    static let warnEvent = "warn"
    static let overEvent = "over"
    /// The sleep check's events: the 80% warning and the limit itself (named as before).
    static let phoneWarnEvent = "phoneWarn"
    static let phoneUsedEvent = "phoneUsed"
    /// "Test the alert" (activity "test.<habit>"): one note after a minute of use, texts written by the app.
    static let testEvent = "test"
    private static let testTextKey = "screenTimeTestText"
    static func saveTestText(title: String, body: String) { defaults?.set([title, body], forKey: testTextKey) }
    static func testText() -> (title: String, body: String) {
        let t = defaults?.stringArray(forKey: testTextKey) ?? []
        return t.count == 2 ? (t[0], t[1]) : ("Fun Streak", "Screen Time check works.")
    }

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
        /// Sleep habits: the nights "Going to bed" was tapped. The fire is lit only then, so only then can it go out.
        /// Nil for a limit habit (its fire is lit all day).
        var litDays: [LocalDay]? = nil
        /// Sleep habits: the morning note, when the night is over.
        var result: Result? = nil
        /// Sleep habits: the notes for a night "Going to bed" was not tapped yet (no fire to put out, but the night still
        /// fails). Nil in configs from before build 153: then nothing is posted before the tap, as before.
        var unlit: Texts? = nil
    }

    struct Texts: Codable, Equatable {
        var warnTitle: String
        var warnBody: String
        var overTitle: String
        var overBody: String
    }

    /// The title and body for a note: the fire texts once "Going to bed" was tapped (or for a limit habit), else the
    /// not-tapped-yet texts.
    static func text(_ kind: Kind, day: LocalDay, config c: Config) -> (title: String, body: String) {
        if let lit = c.litDays, !lit.contains(day), let u = c.unlit {
            return kind == .warn ? (u.warnTitle, u.warnBody) : (u.overTitle, u.overBody)
        }
        return kind == .warn ? (c.warnTitle, c.warnBody) : (c.overTitle, c.overBody)
    }

    /// The morning note for a sleep night (texts in the app's language; reasons stay on this phone).
    struct Result: Codable, Equatable {
        var countedTitle: String
        var countedBody: String
        var missedTitle: String
        var phoneBody: String
        var notTappedBody: String
        /// There was a streak to lose: a night nobody tapped for says nothing otherwise.
        var hadStreak: Bool
    }

    /// What the morning note says for `night`, or nil for no note (switch off, break night, nothing to say).
    static func morningNote(night: LocalDay, config: Config?, failed: Bool, alreadyPosted: Set<String>) -> (title: String, body: String)? {
        guard let c = config, c.enabled, let r = c.result, !c.quietDays.contains(night),
              !alreadyPosted.contains(postedKey(.result, night)) else { return nil }
        let tapped = c.litDays?.contains(night) ?? false
        if failed { return (r.missedTitle, tapped ? r.phoneBody : r.notTappedBody) }
        if tapped { return (r.countedTitle, r.countedBody) }
        return r.hadStreak ? (r.missedTitle, r.notTappedBody) : nil
    }

    /// Post at most one warning of each kind per day, never on a quiet day, never with the switch off, and no "nearly"
    /// once the limit was already reached that day.
    static func shouldPost(_ kind: Kind, day: LocalDay, config: Config?, alreadyPosted: Set<String>, overDay: Bool) -> Bool {
        guard let c = config, c.enabled, !c.quietDays.contains(day) else { return false }
        // Not tapped yet: only with the not-tapped texts (build 153 on); the night fails all the same, so it is said.
        if let lit = c.litDays, !lit.contains(day), c.unlit == nil { return false }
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
