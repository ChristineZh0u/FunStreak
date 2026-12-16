import Foundation

/// Limits and IDs the shared-streak code uses. The CKShare sharing that first owned them is gone (Plan B P7); the
/// public-DB path (PublicStreakSync) keeps the same values so old data and new data agree.
enum SharedStreakSharing {
    /// The habit ID of a person who has not published a link yet (they count as not taking part).
    static let noHabit = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    /// Cap for NEW joins only; people already in stay (§15 #22, Q6).
    /// 20 people in all (the owner plus 19). Bigger streaks cost more than linearly: every change makes everyone sync.
    static let inviteCap = 19
    /// How long a leaver, an ended hub or a quiet owner is waited for.
    static let abandonAfter: TimeInterval = 30 * 86_400
    static let resultsPerMember = 400
    static let exceptionsPerMember = 50

    /// A person's member ID for one stay. A rejoin is another stay, so it is a new membership (§15 #3), even on the same day.
    static func memberID(_ user: UserID, joinDay: LocalDay, stint: Int = 0) -> UUID {
        UserKey.uuid(stint == 0 ? "\(user)|\(joinDay)" : "\(user)|\(joinDay)|\(stint)")
    }
}
