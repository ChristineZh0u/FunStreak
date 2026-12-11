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

    /// The text after the name: "🔥 12", "💯 100", "⌛" or "" (an hourglass shows no number).
    func text(streak: Int) -> String {
        guard let e = emoji else { return "" }
        if self == .hourglass || !Self.showsStreakNumber || streak < 1 { return e }
        return "\(e) \(streak)"
    }

    /// "Mia, checked in, 12 day streak", "Mia, 100 day streak", "Kai, streak about to end", "Lena, not yet".
    func accessibility(name: String, streak: Int) -> String {
        switch self {
        case .none: tr("\(name), not yet")
        case .hourglass: tr("\(name), streak about to end")
        case .hundred: tr("\(name), checked in, 100 day streak")
        case .flame: streak >= 1 && Self.showsStreakNumber ? tr("\(name), checked in, \(String(streak)) day streak") : tr("\(name), checked in")
        }
    }
}
