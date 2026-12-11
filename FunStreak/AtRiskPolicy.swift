import Foundation

/// When a due, incomplete habit with a live streak is shown as "at risk". A separate pure type so the rule can change.
enum AtRiskPolicy {
    /// From this local hour, a not-yet-done due habit with a streak of 1 or more is at risk. Easy to change later.
    static let riskFromHour = 18

    /// Whether a habit is at risk right now.
    /// - due: the habit is due today (a non-due day can't be at risk).
    /// - completedToday: already checked in (or the period target met) today.
    /// - currentStreak: the streak that would be lost (must be >= 1 to be worth warning about).
    /// - now, calendar: the local clock; `riskFromHour` is read in the calendar's time zone.
    /// `dayStartHour`: the hour the app's day starts (0 or 4). Until then, the hours after midnight still belong to today.
    static func isAtRisk(due: Bool, completedToday: Bool, currentStreak: Int, now: Date, calendar: Calendar, dayStartHour: Int = 0) -> Bool {
        guard due, !completedToday, currentStreak >= 1 else { return false }
        let hour = calendar.component(.hour, from: now)
        return hour >= riskFromHour || hour < dayStartHour
    }
}
