import Foundation

/// Shared streaks (docs/SHARED_STREAKS_PLAN.md §3 and §15). Pure value types, no SwiftUI.
/// A shared streak is ONE goal done by several people. Each person keeps their own personal streak (from their own
/// habit, through `StreakCalculator`); the group has a separate streak of periods done together.

/// How a period is judged. Only `.allActive` exists; later rules ("at least N", "group total") become new cases and a new
/// branch in `SharedStreakRules.isMet`.
enum SharedStreakRule: String, Codable, Hashable {
    case allActive

    /// A rule this build does not know (written by a newer phone). The streak is then shown as "Update the app" and not
    /// judged, never counted as a success.
    static func decode(_ raw: String) -> SharedStreakRule? { SharedStreakRule(rawValue: raw) }
}

/// What the group does. The schedule is frozen after creation (§15 #6); the owner may change name, emoji and the target,
/// and a target change applies from the next period start.
struct SharedStreakGoal: Codable, Hashable {
    var name: String
    var emoji: String
    /// Reuses the personal schedule model. Day kinds (daily, weekdays, every-N) have a target of 1 per period.
    var schedule: Schedule
    var rule: SharedStreakRule = .allActive
    /// The day the creator chose to start. The creator is active from the first period starting on or after it.
    var startDay: LocalDay
    /// The owner's first weekday (1 = Sunday ... 7 = Saturday): everyone uses the same weeks (§15 #11).
    var firstWeekday: Int
    /// Target edits by the owner, each effective from a period start. Sorted by `from`.
    var targetChanges: [TargetChange] = []

    struct TargetChange: Codable, Hashable {
        var from: LocalDay
        var target: Int
    }

    /// The per-person target for the period starting at `periodStart`.
    func target(at periodStart: LocalDay) -> Int {
        let base: Int
        if case .timesPerPeriod(_, let n) = schedule { base = n } else { base = 1 }
        return targetChanges.last { $0.from <= periodStart }?.target ?? base
    }
}

/// One person's membership. A rejoin is a NEW member row with a fresh `memberID`; the old row keeps its `leftDay`
/// (§15 #3). `joinDay` is written once, from the joiner's hello, and never changed (§15 #4).
struct SharedStreakMember: Codable, Hashable, Identifiable {
    var memberID: UUID
    var userID: String?
    var name: String
    /// The one personal habit whose check-ins count here. Read only: shared code never writes to it.
    var habitID: UUID
    var joinDay: LocalDay
    var isCreator: Bool = false
    var leftDay: LocalDay?
    /// The member's current time zone (from their latest heartbeat), used for finality.
    var timeZoneID: String
    var heartbeatDays: Set<LocalDay> = []
    var id: UUID { memberID }
}

/// One slot the group is judged on: a single day, or a calendar week/month/year.
struct SharedStreakPeriod: Hashable, Comparable {
    var start: LocalDay
    var end: LocalDay
    static func < (a: SharedStreakPeriod, b: SharedStreakPeriod) -> Bool { a.start < b.start }
}

/// How a finished period ended.
enum SharedPeriodOutcome: String, Codable, Hashable {
    case succeeded, broken, paused, waiting
}

/// The ledger stores runs, not one record per period (§15 #12): consecutive periods with the same outcome are one run.
struct SharedPeriodRun: Codable, Hashable {
    var first: LocalDay        // start of the first period in the run
    var last: LocalDay         // start of the last period in the run
    var count: Int             // number of periods in the run
    var outcome: SharedPeriodOutcome
}

struct SharedStreak: Codable, Hashable, Identifiable {
    var id: UUID
    var goal: SharedStreakGoal
    /// Join order. A person may appear twice after a rejoin (old row has `leftDay`).
    var members: [SharedStreakMember]
    /// Local cache of finished periods. The owner's record is the authority (§15 #2).
    var ledger: [SharedPeriodRun] = []
    /// The owner's published runs, when known. They replace local entries for the periods they cover.
    var ownerLedger: [SharedPeriodRun]? = nil
    var createdDay: LocalDay
    /// Set when the owner ended it; it is read-only history from then on.
    var endedDay: LocalDay? = nil
    /// Set when a newer phone wrote a rule or schema this build cannot read.
    var unsupported: Bool = false
    /// iCloud bookkeeping once the streak is shared (nil while it lives only on this phone).
    var cloud: SharedCloud? = nil
}

/// What this phone remembers about a shared streak's iCloud side. Same model as groups (§19 of SHARING_PLAN): the hub is
/// the owner's (goal, roster, judged periods), each person has their own read-only zone (link, results, heartbeat).
struct SharedCloud: Codable, Hashable {
    enum JoinState: String, Codable { case joining, joined, removed }
    var myUserID: UserID
    var ownerUserID: UserID
    var hubZone: ZoneRef
    var hubShareURL: String?
    var myZone: ZoneRef
    var myShareURL: String
    var joinState: JoinState = .joined
    var roster: [RosterEntry] = []
    var acceptedZones: [ZoneRef] = []
    var myParticipants: [UserID] = []
    /// Owner: invitees' private inboxes. Invitee: mine at the owner.
    var inboxes: [ZoneRef] = []
    var inbox: ZoneRef? = nil
    /// Invited on the hub but not in yet (names or the email/phone), for "Invited, not joined yet".
    var invitedNames: [String] = []
    var isOwner: Bool { myUserID == ownerUserID }
}

/// Decodes one element of a list on its own, so one bad entry does not lose the whole list.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
