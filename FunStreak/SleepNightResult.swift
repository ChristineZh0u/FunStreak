import Foundation

/// How the last finished sleep night went, for the card: counted, not counted and why, or excused by a break.
/// The reasons stay on this phone; friends only see the night's result mark after it syncs.
enum SleepNightResult: Equatable {
    case counted
    case notCounted(Reason)
    case excused

    enum Reason: Equatable {
        case phoneUse       // Screen Time showed phone use after bedtime
        case notTapped      // "Going to bed" was not tapped
        case accessOff      // Screen Time access is off, so the night could not be checked
    }

    /// Nil: nothing to say (not a due night, still being checked, or a night nobody tapped for when there never was a streak).
    /// A night that passed counts even on a break; a break covers the rest.
    static func make(due: Bool, tapped: Bool, outcome: SleepOutcome, excused: Bool, accessOn: Bool, hadStreak: Bool) -> SleepNightResult? {
        guard due else { return nil }
        if tapped && outcome == .passed { return .counted }
        if excused { return .excused }
        guard tapped else { return hadStreak ? .notCounted(.notTapped) : nil }
        switch outcome {
        case .failed: return .notCounted(.phoneUse)
        case .pending: return accessOn ? nil : .notCounted(.accessOff)
        case .passed, .notCheckedIn: return nil
        }
    }

    /// The one line under the sleep card (plain words; the fire above says the rest).
    var line: String {
        switch self {
        case .counted: tr("Last night counted 🔥")
        case .excused: tr("Last night was excused by your break.")
        case .notCounted(.phoneUse): tr("Phone used after bedtime. Last night did not count.")
        case .notCounted(.notTapped): tr("You did not tap Going to bed. Last night did not count.")
        case .notCounted(.accessOff): tr("Screen Time access is off. Last night did not count.")
        }
    }
}
