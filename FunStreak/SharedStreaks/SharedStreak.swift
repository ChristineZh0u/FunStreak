import Foundation

/// Shared streaks (docs/SHARED_STREAKS_PLAN.md §3 and §15). Pure value types, no SwiftUI.
/// A shared streak is ONE goal done by several people. Each person keeps their own personal streak (from their own
/// habit, through `StreakCalculator`); the group has a separate streak of periods done together.

/// How a period is judged. Only `.allActive` exists; later rules ("at least N", "group total") become new cases and a new
/// branch in `SharedStreakRules.isMet`.
enum SharedStreakRule: String, Codable, Hashable {
    case allActive
    /// Revision 3 (docs/GROUPS_VS_PERSONAL_DESIGN.md R4 final): a strict majority of the period's frozen set, each on
    /// their own target. Quiet members count as a miss; a leaver stays in the period they leave; a joiner counts from the
    /// next whole period.
    case majority

    /// A rule this build does not know (written by a newer phone). The streak is then shown as "Update the app" and not
    /// judged, never counted as a success.
    static func decode(_ raw: String) -> SharedStreakRule? { SharedStreakRule(rawValue: raw) }

    /// D9: how many people of a set of `n` must meet their target: strict majority, floor(n/2) + 1. A set under 2 is
    /// paused before this is asked.
    static func minimumRequired(_ n: Int) -> Int { n / 2 + 1 }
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

    /// The rule as written (kept as text, so a rule from a newer phone survives a save on this one).
    var ruleRaw: String? = nil
    /// D1: rule switches, each from a period start, sorted by `from`. Periods before the first one use `.allActive`.
    var ruleChanges: [RuleChange] = []

    struct RuleChange: Codable, Hashable {
        var from: LocalDay
        var rule: String
    }

    /// False when a newer phone wrote a rule this build cannot judge.
    var isRuleKnown: Bool {
        (ruleRaw.map { SharedStreakRule(rawValue: $0) != nil } ?? true) && ruleChanges.allSatisfy { SharedStreakRule(rawValue: $0.rule) != nil }
    }

    /// The rule in force for the period starting at `periodStart` (D1: history keeps the rule it was judged by).
    func rule(at periodStart: LocalDay) -> SharedStreakRule {
        guard !ruleChanges.isEmpty else { return rule }
        guard let c = ruleChanges.last(where: { $0.from <= periodStart }) else { return .allActive }
        return SharedStreakRule(rawValue: c.rule) ?? .allActive
    }

    /// The group is on (or switching to) the majority rule: per-member targets, so a linked habit may have its own count.
    var usesMajority: Bool { rule == .majority || ruleChanges.contains { $0.rule == SharedStreakRule.majority.rawValue } }

    /// D1, the owner's phone: an `.allActive` group switches to `.majority` from the next period start after `today`
    /// (never a started or final period); a group that has not started yet switches at once. Once a switch day has
    /// come, the goal-level rule (what older builds read) becomes the rule in force, so they turn read-only only then.
    /// Returns nil when nothing changes.
    func migrated(today: LocalDay) -> SharedStreakGoal? {
        guard isRuleKnown else { return nil }
        var g = self
        if g.rule == .allActive && g.ruleChanges.isEmpty {
            let start = SharedStreakPeriods.resolvedStart(g)
            if start > today { g.rule = .majority }
            else {
                let from = SharedStreakPeriods.firstPeriod(startingOnOrAfter: today.adding(1), goal: g).start
                g.ruleChanges = [RuleChange(from: from, rule: SharedStreakRule.majority.rawValue)]
            }
        }
        if !g.ruleChanges.isEmpty {
            let now = g.ruleChanges.last(where: { $0.from <= today }).flatMap { SharedStreakRule(rawValue: $0.rule) } ?? .allActive
            g.rule = now
        }
        return g == self ? nil : g
    }

    init(name: String, emoji: String, schedule: Schedule, rule: SharedStreakRule = .allActive, startDay: LocalDay,
         firstWeekday: Int, targetChanges: [TargetChange] = []) {
        self.name = name; self.emoji = emoji; self.schedule = schedule; self.rule = rule; self.startDay = startDay
        self.firstWeekday = firstWeekday; self.targetChanges = targetChanges
    }

    /// The per-person target for the period starting at `periodStart`: the latest change from on or before it.
    func target(at periodStart: LocalDay) -> Int {
        let base: Int
        if case .timesPerPeriod(_, let n) = schedule { base = n } else { base = 1 }
        return targetChanges.filter { $0.from <= periodStart }.max { $0.from < $1.from }?.target ?? base
    }

    /// The owner changes the target from the NEXT period start after `today` (never the current or a past period).
    mutating func changeTarget(to target: Int, today: LocalDay) {
        let max: Int = { if case .timesPerPeriod(let p, _) = schedule { return Schedule.maxTimes(p) } else { return 1 } }()
        let from = SharedStreakPeriods.next(after: SharedStreakPeriods.period(containing: today, goal: self)
                                            ?? SharedStreakPeriods.firstPeriod(startingOnOrAfter: today, goal: self), goal: self).start
        targetChanges.removeAll { $0.from >= from }
        targetChanges.append(TargetChange(from: from, target: Swift.min(Swift.max(target, 1), max)))
        targetChanges.sort { $0.from < $1.from }
    }

    private enum CodingKeys: String, CodingKey { case name, emoji, schedule, rule, startDay, firstWeekday, targetChanges, ruleChanges }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? "🔥"
        schedule = (try c.decodeIfPresent(Schedule.self, forKey: .schedule) ?? .daily).validated()
        let raw = try c.decodeIfPresent(String.self, forKey: .rule) ?? SharedStreakRule.allActive.rawValue
        rule = SharedStreakRule(rawValue: raw) ?? .allActive
        ruleRaw = raw == rule.rawValue ? nil : raw
        startDay = try c.decode(LocalDay.self, forKey: .startDay)
        firstWeekday = Swift.min(Swift.max(try c.decodeIfPresent(Int.self, forKey: .firstWeekday) ?? 1, 1), 7)
        targetChanges = (try c.decodeIfPresent([TargetChange].self, forKey: .targetChanges) ?? []).sorted { $0.from < $1.from }
        ruleChanges = ((try? c.decodeIfPresent([RuleChange].self, forKey: .ruleChanges)) ?? []).sorted { $0.from < $1.from }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(emoji, forKey: .emoji)
        try c.encode(schedule, forKey: .schedule)
        try c.encode(ruleRaw ?? rule.rawValue, forKey: .rule)
        try c.encode(startDay, forKey: .startDay)
        try c.encode(firstWeekday, forKey: .firstWeekday)
        try c.encode(targetChanges, forKey: .targetChanges)
        if !ruleChanges.isEmpty { try c.encode(ruleChanges, forKey: .ruleChanges) }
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
    /// D2/D7: this member's own target, each change from the member's local day of the change (sorted). Nil: an older
    /// build that publishes none (judged on the goal target, and never handed the group).
    var targets: [SharedStreakGoal.TargetChange]? = nil
    /// Their profile picture (1...30) from their member record; nil for an older build (shown with initials).
    var avatar: Int? = nil
    var id: UUID { memberID }

    init(memberID: UUID, userID: String?, name: String, habitID: UUID, joinDay: LocalDay, isCreator: Bool = false,
         leftDay: LocalDay? = nil, timeZoneID: String, heartbeatDays: Set<LocalDay> = [], targets: [SharedStreakGoal.TargetChange]? = nil) {
        self.memberID = memberID; self.userID = userID; self.name = name; self.habitID = habitID; self.joinDay = joinDay
        self.isCreator = isCreator; self.leftDay = leftDay; self.timeZoneID = timeZoneID; self.heartbeatDays = heartbeatDays
        self.targets = targets
    }

    private enum CodingKeys: String, CodingKey { case memberID, userID, name, habitID, joinDay, isCreator, leftDay, timeZoneID, heartbeatDays, targets, avatar }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        memberID = try c.decode(UUID.self, forKey: .memberID)
        userID = try c.decodeIfPresent(String.self, forKey: .userID)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        habitID = try c.decode(UUID.self, forKey: .habitID)
        joinDay = try c.decode(LocalDay.self, forKey: .joinDay)
        isCreator = try c.decodeIfPresent(Bool.self, forKey: .isCreator) ?? false
        leftDay = try c.decodeIfPresent(LocalDay.self, forKey: .leftDay)
        timeZoneID = try c.decodeIfPresent(String.self, forKey: .timeZoneID) ?? "UTC"
        heartbeatDays = try c.decodeIfPresent(Set<LocalDay>.self, forKey: .heartbeatDays) ?? []
        targets = try? c.decodeIfPresent([SharedStreakGoal.TargetChange].self, forKey: .targets)
        avatar = Avatars.valid(try? c.decodeIfPresent(Int.self, forKey: .avatar))
    }
}

/// D2/D7: a member's own target list, published in their member record. Pure.
enum MemberTargets {
    static let maxEntries = 50

    /// The per-period count a habit asks for (1 for day kinds).
    static func target(of schedule: Schedule) -> Int {
        if case .timesPerPeriod(_, let n) = schedule { return n }
        return 1
    }

    static func maxTarget(_ schedule: Schedule) -> Int {
        if case .timesPerPeriod(let p, _) = schedule { return Schedule.maxTimes(p) }
        return 1
    }

    /// My list after my habit now asks for `current`: a change is dated today (D2 immediate) and replaces any entry
    /// from today on.
    static func updated(_ list: [SharedStreakGoal.TargetChange]?, current: Int, joinDay: LocalDay, today: LocalDay) -> [SharedStreakGoal.TargetChange] {
        guard var l = list, !l.isEmpty else { return [.init(from: joinDay, target: current)] }
        if l.last?.target == current { return l }
        l.removeAll { $0.from >= today }
        if l.isEmpty { return [.init(from: min(joinDay, today), target: current)] }
        if l.last?.target != current { l.append(.init(from: today, target: current)) }
        return Array(l.suffix(maxEntries))
    }

    /// Another member's list as read: clamped to the schedule's range, no future days, bounded, sorted.
    static func cleaned(_ list: [SharedStreakGoal.TargetChange]?, schedule: Schedule, today: LocalDay) -> [SharedStreakGoal.TargetChange]? {
        guard let list else { return nil }
        let maxT = maxTarget(schedule)
        return Array(list.filter { $0.from <= today.adding(1) }
            .map { SharedStreakGoal.TargetChange(from: $0.from, target: min(max($0.target, 1), maxT)) }
            .sorted { $0.from < $1.from }.suffix(maxEntries))
    }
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

/// P9: a photo another member posted, after every check (listed, right creator, right key, not expired).
struct SharedPhoto: Codable, Hashable {
    var userID: UserID
    var day: LocalDay
    var name: String
    var gen: Int
    /// Server time of the record.
    var createdAt: Date
    /// The post's edit number (from the writer's listing), the short note, and whether it has a photo (nil = yes).
    var rev: Int? = nil
    var caption: String? = nil
    var hasImage: Bool? = nil
    /// Changed after it was posted: the Feed shows a small "edited" next to the time.
    var edited: Bool? = nil

    var showsImage: Bool { hasImage != false }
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
    /// The creator's iCloud user, kept through hand-offs (their first day is the start day, not join + 1).
    var creatorUserID: UserID? = nil
    /// Plan B: the public-database side (docs/PUBLIC_DB_PLAN.md). Nil for local-only and old CKShare streaks.
    var pub: PublicShare? = nil
    /// P7: an old CKShare streak made local-only. The detail says the together history starts fresh.
    var legacyFresh: Bool? = nil
    /// P9: other people's checked photos (metadata only; the sealed bytes are in PhotoCache).
    var photos: [SharedPhoto] = []
    /// Feed F1: other members' milestone facts, by user ID, as read from their member records.
    var feedMarks: [String: FeedMarks] = [:]
    /// Feed F3: other people's likes as read (user -> item key -> like), and when each person's record was last seen
    /// (a missing record keeps the cache 2 days, so a key change does not blank the Feed).
    var reactions: [String: [String: FeedLike]] = [:]
    var reactionsSeenAt: [String: Date] = [:]

    init(id: UUID, goal: SharedStreakGoal, members: [SharedStreakMember], ledger: [SharedPeriodRun] = [],
         ownerLedger: [SharedPeriodRun]? = nil, createdDay: LocalDay, endedDay: LocalDay? = nil, unsupported: Bool = false,
         cloud: SharedCloud? = nil) {
        self.id = id; self.goal = goal; self.members = members; self.ledger = ledger; self.ownerLedger = ownerLedger
        self.createdDay = createdDay; self.endedDay = endedDay; self.unsupported = unsupported; self.cloud = cloud
    }

    private enum CodingKeys: String, CodingKey { case id, goal, members, ledger, ownerLedger, createdDay, endedDay, unsupported, cloud, creatorUserID, pub, legacyFresh, photos, feedMarks, reactions, reactionsSeenAt }

    /// Every field that has a default is optional in the file, and a bad member, run or cloud part does not drop the
    /// whole streak (review M2d #4): the next save would erase it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        goal = try c.decode(SharedStreakGoal.self, forKey: .goal)
        members = (try? c.decodeIfPresent([Lenient<SharedStreakMember>].self, forKey: .members))?.compactMap(\.value) ?? []
        ledger = (try? c.decodeIfPresent([SharedPeriodRun].self, forKey: .ledger)) ?? []
        ownerLedger = try? c.decodeIfPresent([SharedPeriodRun].self, forKey: .ownerLedger)
        createdDay = try c.decodeIfPresent(LocalDay.self, forKey: .createdDay) ?? goal.startDay
        endedDay = try? c.decodeIfPresent(LocalDay.self, forKey: .endedDay)
        unsupported = (try? c.decodeIfPresent(Bool.self, forKey: .unsupported)) ?? false
        cloud = try? c.decodeIfPresent(SharedCloud.self, forKey: .cloud)
        creatorUserID = try? c.decodeIfPresent(UserID.self, forKey: .creatorUserID)
        pub = try? c.decodeIfPresent(PublicShare.self, forKey: .pub)
        legacyFresh = try? c.decodeIfPresent(Bool.self, forKey: .legacyFresh)
        photos = (try? c.decodeIfPresent([SharedPhoto].self, forKey: .photos)) ?? []
        feedMarks = (try? c.decodeIfPresent([String: FeedMarks].self, forKey: .feedMarks)) ?? [:]
        reactions = (try? c.decodeIfPresent([String: [String: FeedLike]].self, forKey: .reactions)) ?? [:]
        reactionsSeenAt = (try? c.decodeIfPresent([String: Date].self, forKey: .reactionsSeenAt)) ?? [:]
    }

    /// Judging this streak is not safe on this build (a newer rule or schema): only link, heartbeat and leave run.
    var isReadOnlyHere: Bool { unsupported || !goal.isRuleKnown }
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
    /// When the hub, or a member's zone, was first seen missing. A destructive inference needs it still missing at least
    /// an hour later (review M4b #11), not just two quick syncs.
    var hubMissingSince: Date? = nil
    var zoneMissingSince: [ZoneRef: Date] = [:]
    var isOwner: Bool { myUserID == ownerUserID }

    init(myUserID: UserID, ownerUserID: UserID, hubZone: ZoneRef, hubShareURL: String?, myZone: ZoneRef, myShareURL: String,
         joinState: JoinState = .joined, roster: [RosterEntry] = []) {
        self.myUserID = myUserID; self.ownerUserID = ownerUserID; self.hubZone = hubZone; self.hubShareURL = hubShareURL
        self.myZone = myZone; self.myShareURL = myShareURL; self.joinState = joinState; self.roster = roster
    }

    private enum CodingKeys: String, CodingKey {
        case myUserID, ownerUserID, hubZone, hubShareURL, myZone, myShareURL, joinState, roster, acceptedZones, myParticipants
        case inboxes, inbox, invitedNames, hubMissingSince, zoneMissingSince
    }

    /// Fields added later are optional in the file, so an update never loses the cloud link.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        myUserID = try c.decode(UserID.self, forKey: .myUserID)
        ownerUserID = try c.decode(UserID.self, forKey: .ownerUserID)
        hubZone = try c.decode(ZoneRef.self, forKey: .hubZone)
        hubShareURL = try c.decodeIfPresent(String.self, forKey: .hubShareURL)
        myZone = try c.decode(ZoneRef.self, forKey: .myZone)
        myShareURL = try c.decodeIfPresent(String.self, forKey: .myShareURL) ?? ""
        joinState = (try? c.decodeIfPresent(JoinState.self, forKey: .joinState)) ?? .joined
        roster = (try? c.decodeIfPresent([Lenient<RosterEntry>].self, forKey: .roster))?.compactMap(\.value) ?? []
        acceptedZones = (try? c.decodeIfPresent([ZoneRef].self, forKey: .acceptedZones)) ?? []
        myParticipants = (try? c.decodeIfPresent([UserID].self, forKey: .myParticipants)) ?? []
        inboxes = (try? c.decodeIfPresent([ZoneRef].self, forKey: .inboxes)) ?? []
        inbox = try? c.decodeIfPresent(ZoneRef.self, forKey: .inbox)
        invitedNames = (try? c.decodeIfPresent([String].self, forKey: .invitedNames)) ?? []
        hubMissingSince = try? c.decodeIfPresent(Date.self, forKey: .hubMissingSince)
        zoneMissingSince = (try? c.decodeIfPresent([ZoneRef: Date].self, forKey: .zoneMissingSince)) ?? [:]
    }
}

/// Decodes one element of a list on its own, so one bad entry does not lose the whole list.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
