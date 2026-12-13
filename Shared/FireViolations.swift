import Foundation

/// The moment the phone check says "over" (a sleep night's phone use, or a Screen Time limit day), written by the Screen Time
/// extension into the App Group, and read by the app the next time it opens. The app plays the dying fire once per violation
/// (`shown`). No server, no CloudKit: friends see the result only when this phone syncs the settled night or day.
struct FireViolations {
    var defaults: UserDefaults? = UserDefaults(suiteName: AppGroupNightStore.groupID)

    private func key(_ habit: UUID) -> String { "fireViolation.\(habit.uuidString)" }
    private func shownKey(_ habit: UUID) -> String { "fireShown.\(habit.uuidString)" }

    /// day (a sleep night's evening, or the limit day) -> when it happened. The first time counts.
    func all(habit: UUID) -> [LocalDay: Date] {
        let raw = defaults?.dictionary(forKey: key(habit)) as? [String: Double] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in LocalDay(k).map { ($0, Date(timeIntervalSince1970: v)) } })
    }

    func record(_ day: LocalDay, at: Date, habit: UUID) {
        var raw = defaults?.dictionary(forKey: key(habit)) as? [String: Double] ?? [:]
        if raw[day.description] == nil { raw[day.description] = at.timeIntervalSince1970 }
        // shortcut: keeps the newest 30 days; older ones were long settled.
        defaults?.set(raw.filter { Array(raw.keys.sorted().suffix(30)).contains($0.key) }, forKey: key(habit))
    }

    func shown(habit: UUID) -> Set<LocalDay> { Set((defaults?.stringArray(forKey: shownKey(habit)) ?? []).compactMap(LocalDay.init)) }

    func markShown(_ day: LocalDay, habit: UUID) {
        var list = defaults?.stringArray(forKey: shownKey(habit)) ?? []
        if !list.contains(day.description) { list.append(day.description) }
        defaults?.set(Array(list.sorted().suffix(30)), forKey: shownKey(habit))
    }

    /// Which violation plays the dying fire now: the newest one not shown yet, from yesterday on, that really killed a lit fire.
    /// - lit: when the fire was lit for that day (a sleep check-in time); nil for a limit day (lit all day). A violation
    ///   before the tap, or a night with no tap, has no fire to kill.
    /// - excused: a break day or night: nothing was judged.
    enum Lit { case always, at(Date), never }

    static func pending(violations: [LocalDay: Date], shown: Set<LocalDay>, today: LocalDay, lit: (LocalDay) -> Lit,
                        excused: (LocalDay) -> Bool) -> LocalDay? {
        for day in violations.keys.sorted(by: >) where day >= today.adding(-1) && !shown.contains(day) {
            guard let at = violations[day], !excused(day) else { continue }
            switch lit(day) {
            case .never: continue                                 // no tap: no fire to kill
            case .always: return day
            case .at(let litAt): if litAt <= at { return day }
            }
        }
        return nil
    }
}
