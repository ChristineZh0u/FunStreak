import Foundation

/// The small mark after a person's name (Snapchat style). One pure place for the choice, so more milestones can be
/// added later (a new case in `milestone`).
///  - checked in for the period: 🔥, or 💯 on exactly a 100 streak (🔥 again after);
///  - not checked in, has a streak, and the deadline is near (`nearWindow`): ⌛;
///  - otherwise nothing.
enum StreakMark: Equatable {
    case none, flame, hundred, hourglass

    /// "Near": the last 3 hours before the person's deadline (the end of the period in their own time zone).
    static let nearWindow: TimeInterval = 3 * 3600
    /// Shows the person's own streak number after the mark ("🔥 12"). One switch, so the mark can stand alone.
    static let showsStreakNumber = true

    /// The emoji for a streak count that is checked in: 💯 on 100, else 🔥. Also used for a group streak badge.
    static func milestone(_ streak: Int) -> String { streak == 100 ? "💯" : "🔥" }

    /// The mark in front of a GROUP streak ("🔥 8 days"): the same 🔥 / 💯 as for people, nothing at 0 or while the group is paused.
    static func groupEmoji(streak: Int, paused: Bool) -> String? { streak >= 1 && !paused ? milestone(streak) : nil }

    /// "🔥 8 days" or "8 days": the group streak as the card and the group page show it.
    static func groupText(_ duration: String, streak: Int, paused: Bool) -> String {
        groupEmoji(streak: streak, paused: paused).map { "\($0) \(duration)" } ?? duration
    }

    static func isAtRisk(streak: Int, now: Date, deadline: Date) -> Bool {
        streak >= 1 && now < deadline && now >= deadline.addingTimeInterval(-nearWindow)
    }

    static func mark(checkedIn: Bool, streak: Int, now: Date, deadline: Date) -> StreakMark {
        if checkedIn { return milestone(streak) == "💯" ? .hundred : .flame }
        return isAtRisk(streak: streak, now: now, deadline: deadline) ? .hourglass : .none
    }

    var emoji: String? {
        switch self {
        case .none: nil
        case .flame: "🔥"
        case .hundred: "💯"
        case .hourglass: "⌛"
        }
    }

    /// The short unit after the number: nothing for days ("🔥 12"), "w" for weeks ("🔥 4w"), "mo" and "y" for months and years.
    static func unitSuffix(_ unit: TodayViewModel.Unit) -> String {
        switch unit {
        case .day: ""
        case .week: "w"
        case .month: "mo"
        case .year: "y"
        }
    }

    /// The text after the name: "🔥 12", "🔥 4w", "💯 100", "⌛" or "" (an hourglass shows no number).
    func text(streak: Int, unit: TodayViewModel.Unit = .day) -> String {
        guard let e = emoji else { return "" }
        if self == .hourglass || !Self.showsStreakNumber || streak < 1 { return e }
        return "\(e) \(streak)\(Self.unitSuffix(unit))"
    }

    /// "Mia, checked in, 12 day streak" (or "4 week streak"), "Kai, streak about to end", "Lena, not yet".
    func accessibility(name: String, streak: Int, unit: TodayViewModel.Unit = .day) -> String {
        switch self {
        case .none: tr("\(name), not yet")
        case .hourglass: tr("\(name), streak about to end")
        case .hundred: tr("\(name), checked in, \(streakPhrase(streak, unit))")
        case .flame: streak >= 1 && Self.showsStreakNumber ? tr("\(name), checked in, \(streakPhrase(streak, unit))") : tr("\(name), checked in")
        }
    }
}
