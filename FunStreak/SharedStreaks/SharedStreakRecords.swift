import Foundation

/// Cloud records for shared streaks (plan §6, §15 #13). Same single record type and zones model as groups, with their own
/// zone prefix: an older build looks only for "hub-" zones and a `group` record, so it never misreads a shared streak.
enum SharedKind {
    /// The goal, in the hub, written by the owner.
    static let goal = "sharedGoal"
    /// The owner's judged periods (runs), in the hub. The authority over every phone's local cache (§15 #2).
    static let periods = "periodRuns"
    /// A member's one linked habit for this shared streak, in their own zone.
    static let link = "streakLink"
}

enum SharedNames {
    static let goal = "goal"
    static let periods = "periods"
    static let link = "streak-link"
}

enum SharedZones {
    static func hub(_ id: UUID) -> String { "ss-hub-\(id.uuidString.lowercased())" }
    static func inbox(_ id: UUID, user: UserID) -> String { "ss-inbox-\(id.uuidString.lowercased())-\(UserKey.hex(user))" }
    static func member(_ id: UUID, user: UserID) -> String { "ss-m-\(id.uuidString.lowercased())-\(UserKey.hex(user))" }
    static func isHub(_ name: String) -> Bool { name.hasPrefix("ss-hub-") }
}

struct SharedGoalPayload: Codable, Equatable {
    var schemaVersion: Int
    var streakID: String
    var name: String
    var emoji: String
    var schedule: Schedule
    var rule: String
    var startDay: LocalDay
    var firstWeekday: Int
    var targetChanges: [SharedStreakGoal.TargetChange]
    var createdDay: LocalDay
    var ownerUserID: String
    var endedDay: LocalDay?
    /// The creator (kept through hand-offs). Absent in records from before M4b.
    var creatorUserID: String?
    /// D1: rule switches (absent before build 141; older builds ignore it and read only `rule`).
    var ruleChanges: [SharedStreakGoal.RuleChange]? = nil
}

struct PeriodRunsPayload: Codable, Equatable {
    struct Run: Codable, Equatable {
        var first: LocalDay
        var last: LocalDay
        var count: Int
        var outcome: String
    }
    var streakID: String
    var runs: [Run]
}

struct StreakLinkPayload: Codable, Equatable {
    var streakID: String
    var habitID: UUID
    var name: String
    /// Written once from the joiner's own hello; never changed (§15 #4).
    var joinDay: LocalDay
    var timeZoneID: String
}

/// What a phone accepts from a record written by someone else. Every check is here, so the cloud code only reads.
enum SharedRecordRules {
    /// The schema this build writes and understands. A higher one is shown as "Update the app" and not judged.
    static let schemaVersion = 2
    static let maxTargetChanges = 50
    static let maxRuleChanges = 20
    static let maxRuns = 2000
    static let maxRunLength = 20_000

    /// A record is the owner's only when the owner both created and last changed it, in the owner's own hub.
    static func isOwners(_ rec: BackendRecord, hub: ZoneRef) -> Bool {
        rec.zone == hub && rec.creator == hub.owner && rec.lastModifiedBy == hub.owner
    }

    struct Goal: Equatable {
        var streakID: UUID
        var goal: SharedStreakGoal
        var createdDay: LocalDay
        var endedDay: LocalDay?
        var unsupported: Bool
        var creatorUserID: UserID?
    }

    /// The goal from the hub, cleaned and clamped, or nil when it is not the owner's or does not belong to this hub.
    static func goal(_ rec: BackendRecord, hub: ZoneRef) -> Goal? {
        guard rec.kind == SharedKind.goal, isOwners(rec, hub: hub),
              let p: SharedGoalPayload = SharedCodec.decode(rec.payload),
              let id = UUID(uuidString: p.streakID), SharedZones.hub(id) == hub.name, p.ownerUserID == hub.owner
        else { return nil }
        return goal(p, streakID: id)
    }

    /// The checks that do not depend on where the goal came from (also used by the public-DB hub, Plan B).
    static func goal(_ p: SharedGoalPayload, streakID id: UUID) -> Goal? {
        guard p.streakID == id.uuidString, p.schemaVersion >= schemaVersion else { return nil }   // an older schema is not a shared-streak goal
        // A start far from the creation day is not a real goal.
        guard abs(p.createdDay.days(to: p.startDay)) <= 366 else { return nil }
        let rule = SharedStreakRule.decode(p.rule)
        let schedule = p.schedule.validated()
        let maxTarget: Int = { if case .timesPerPeriod(let per, _) = schedule { return Schedule.maxTimes(per) } else { return 1 } }()
        let changes = p.targetChanges.prefix(maxTargetChanges)
            .map { SharedStreakGoal.TargetChange(from: $0.from, target: min(max($0.target, 1), maxTarget)) }
            .sorted { $0.from < $1.from }
        let cleanName = Limits.clean(p.name, max: 40)
        let goal = SharedStreakGoal(name: cleanName.isEmpty ? tr("Shared streak") : cleanName, emoji: Limits.emoji(p.emoji, fallback: "🔥"),
                                    schedule: schedule, rule: rule ?? .allActive, startDay: p.startDay,
                                    firstWeekday: min(max(p.firstWeekday, 1), 7), targetChanges: Array(changes))
        let ruleChanges = (p.ruleChanges ?? []).prefix(maxRuleChanges).sorted { $0.from < $1.from }
        let unknownChange = ruleChanges.contains { SharedStreakRule.decode($0.rule) == nil }
        var g = Goal(streakID: id, goal: goal, createdDay: p.createdDay, endedDay: p.endedDay,
                     unsupported: rule == nil || unknownChange || p.schemaVersion > schemaVersion, creatorUserID: p.creatorUserID)
        if rule == nil { g.goal.ruleRaw = p.rule }                         // keep a newer rule as written
        g.goal.ruleChanges = ruleChanges
        return g
    }

    /// The owner's judged periods, or nil when not the owner's, for another streak, or with an outcome this build does not
    /// know (then the local cache is used instead of guessing).
    static func runs(_ rec: BackendRecord, hub: ZoneRef, streakID: UUID) -> [SharedPeriodRun]? {
        guard rec.kind == SharedKind.periods, isOwners(rec, hub: hub),
              let p: PeriodRunsPayload = SharedCodec.decode(rec.payload) else { return nil }
        return runs(p, streakID: streakID)
    }

    static func runs(_ p: PeriodRunsPayload, streakID: UUID) -> [SharedPeriodRun]? {
        guard p.streakID == streakID.uuidString else { return nil }
        var out: [SharedPeriodRun] = []
        for r in p.runs.prefix(maxRuns) {
            // A run of 0 periods is never written by an owner: reject the whole record and use the local cache.
            guard let outcome = SharedPeriodOutcome(rawValue: r.outcome), r.first <= r.last, r.count >= 1 else { return nil }
            if let prev = out.last, r.first <= prev.last { return nil }          // runs must be in order, not overlapping
            out.append(SharedPeriodRun(first: r.first, last: r.last, count: min(max(r.count, 1), maxRunLength), outcome: outcome))
        }
        return out
    }

    /// A member's link from their own zone: written by them, for this streak, with a plausible join day.
    static func link(_ rec: BackendRecord, memberZone: ZoneRef, streakID: UUID, createdDay: LocalDay, today: LocalDay) -> StreakLinkPayload? {
        guard rec.kind == SharedKind.link, rec.zone == memberZone, rec.creator == memberZone.owner,
              rec.lastModifiedBy == memberZone.owner, memberZone.name == SharedZones.member(streakID, user: memberZone.owner),
              var p: StreakLinkPayload = SharedCodec.decode(rec.payload), p.streakID == streakID.uuidString,
              p.joinDay >= createdDay.adding(-1), p.joinDay <= today.adding(1)
        else { return nil }
        p.name = Limits.clean(p.name, max: 40)
        if TimeZone(identifier: p.timeZoneID) == nil { p.timeZoneID = "UTC" }
        return p
    }

    static func payload(_ s: SharedStreak, owner: UserID) -> SharedGoalPayload {
        SharedGoalPayload(schemaVersion: schemaVersion, streakID: s.id.uuidString, name: s.goal.name, emoji: s.goal.emoji,
                          schedule: s.goal.schedule, rule: s.goal.ruleRaw ?? s.goal.rule.rawValue, startDay: s.goal.startDay,
                          firstWeekday: s.goal.firstWeekday, targetChanges: s.goal.targetChanges, createdDay: s.createdDay,
                          ownerUserID: owner, endedDay: s.endedDay, creatorUserID: s.creatorUserID,
                          ruleChanges: s.goal.ruleChanges.isEmpty ? nil : s.goal.ruleChanges)
    }

    /// shortcut: keeps only the newest `maxRuns` runs (years of alternating outcomes); upgrade by folding older runs into
    /// one summary record if a streak ever gets that long.
    static func payload(runs: [SharedPeriodRun], streakID: UUID) -> PeriodRunsPayload {
        PeriodRunsPayload(streakID: streakID.uuidString,
                          runs: runs.suffix(maxRuns).map { .init(first: $0.first, last: $0.last, count: $0.count, outcome: $0.outcome.rawValue) })
    }
}
