import Foundation
import os

struct Habit: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var sleep: SleepSettings?   // set for a Sleep habit.
    /// Set for a Screen Time limit habit (docs/SCREEN_LIMIT_PLAN.md). Never together with `sleep`.
    var screenLimit: ScreenLimitSettings? = nil
    /// How often the habit is due. Absent in data written before schedules; decodes as `.daily` (migration).
    var schedule: Schedule = .daily

    enum CodingKeys: String, CodingKey { case id, name, emoji, sleep, schedule, screenLimit }
    init(id: UUID = UUID(), name: String, emoji: String, sleep: SleepSettings? = nil, schedule: Schedule = .daily,
         screenLimit: ScreenLimitSettings? = nil) {
        self.id = id; self.name = name; self.emoji = emoji; self.sleep = sleep; self.schedule = schedule; self.screenLimit = screenLimit
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        emoji = try c.decode(String.self, forKey: .emoji)
        sleep = try c.decodeIfPresent(SleepSettings.self, forKey: .sleep)
        schedule = (try? c.decodeIfPresent(Schedule.self, forKey: .schedule)) ?? .daily
        screenLimit = try? c.decodeIfPresent(ScreenLimitSettings.self, forKey: .screenLimit)
    }
}

struct Member: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String

    /// The owner is stored as "Me" but shown in the chosen app language.
    var displayName: String { id == AppData.meID ? tr("Me") : name }
}

/// `none` is stored on purpose: an un-check is a real change that must win a merge (plan §3.7).
enum ResultStatus: String, Codable { case none, done, passed, failed }

/// Why a day was excused from the streak. Shown as an icon and one word; the note is private by default.
enum ExceptionReason: String, Codable, CaseIterable {
    case vacation, emergency, sick, other
    var icon: String {
        switch self { case .vacation: "🏖️"; case .emergency: "🚑"; case .sick: "🤒"; case .other: "⭐️" }
    }
}

enum ExceptionState: String, Codable { case pending, approved, declined }

/// A day (or range) excused from a habit's streak: a vacation, emergency, sick day, or a planned break.
/// For a personal habit it is approved at once; for a group habit it is a request the group answers.
struct StreakException: Codable, Hashable, Identifiable {
    var id = UUID()
    var habitID: Habit.ID
    var startDay: LocalDay
    var endDay: LocalDay          // inclusive; equals startDay for a single day
    var reason: ExceptionReason
    var note: String = ""         // max 80 chars, private unless shared
    var shareNote = false
    var state: ExceptionState = .approved
    var requestedAt: Date
    var timeZoneID: String

    /// The group member who owns this exception, for one imported from a peer's zone. Nil for my own (absent in
    /// older data).
    var ownerID: UUID?

    /// Whether this exception covers a given day.
    func covers(_ day: LocalDay) -> Bool { day >= startDay && day <= endDay }

    /// Every day this exception covers.
    var daySet: [LocalDay] {
        guard startDay <= endDay else { return [] }
        return (0...startDay.days(to: endDay)).map { startDay.adding($0) }
    }
}

/// One result per member, habit and local day. Sleep habits use the night key (the evening the night starts).
struct DayResult: Codable, Hashable {
    var memberID: UUID
    var habitID: Habit.ID
    var day: LocalDay
    var status: ResultStatus
    var updatedAt: Date
    var timeZoneID: String
    /// Sleep: set when the night is settled in the morning. Daily habits settle at the end of the local day.
    var settled = false
    /// A check-in written after its day, through the "did you forget?" prompt. Shown with a small "late" tag.
    var late = false
    /// A day a streak save covered (for an imported peer's day; my own saved days live in AppData.savedDays).
    /// Absent in older data. A peer phone that predates saves reads such a day as its underlying `status` (a miss).
    var saved = false

    var isSuccess: Bool { status == .done || status == .passed }

    enum CodingKeys: String, CodingKey { case memberID, habitID, day, status, updatedAt, timeZoneID, settled, late, saved }
    init(memberID: UUID, habitID: Habit.ID, day: LocalDay, status: ResultStatus, updatedAt: Date, timeZoneID: String,
         settled: Bool = false, late: Bool = false, saved: Bool = false) {
        self.memberID = memberID; self.habitID = habitID; self.day = day; self.status = status
        self.updatedAt = updatedAt; self.timeZoneID = timeZoneID; self.settled = settled; self.late = late; self.saved = saved
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        memberID = try c.decode(UUID.self, forKey: .memberID)
        habitID = try c.decode(Habit.ID.self, forKey: .habitID)
        day = try c.decode(LocalDay.self, forKey: .day)
        status = try c.decode(ResultStatus.self, forKey: .status)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        timeZoneID = try c.decode(String.self, forKey: .timeZoneID)
        settled = try c.decodeIfPresent(Bool.self, forKey: .settled) ?? false
        late = try c.decodeIfPresent(Bool.self, forKey: .late) ?? false
        saved = try c.decodeIfPresent(Bool.self, forKey: .saved) ?? false
    }
}

struct SuggestedGoal: Codable, Hashable {
    var name: String
    var emoji: String
    var latestBedtimeMinutes: Int?
}

enum MembershipState: String, Codable { case pending, approved }

struct Membership: Codable, Hashable, Identifiable {
    var memberID: UUID
    var name: String
    var joinedAt: Date
    var joinDay: LocalDay
    var leftDay: LocalDay?
    var state: MembershipState = .approved
    var isDemo = false
    /// The member's iCloud user ID for a real group member. Nil for me before sharing and for pretend people.
    var userID: String?
    var timeZoneID: String
    /// Local days the member's app was seen. Used for "inactive" (plan D1).
    var heartbeatDays: Set<LocalDay> = []

    var id: UUID { memberID }
    var isMe: Bool { memberID == AppData.meID }
    var displayName: String { isMe ? tr("Me") : name }
    var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
}

struct GroupLink: Codable, Hashable {
    var memberID: UUID
    var habitID: Habit.ID
    var isSleep: Bool
    var linkedDay: LocalDay
    var unlinkedDay: LocalDay?
    var showHistory = true
    var showBedtime = false
    /// For a habit that belongs to another person: the name and emoji they chose to share.
    var name: String?
    var emoji: String?
    /// The habit's schedule, so another phone can judge which days the member is due. Absent in older data: every day.
    var schedule: Schedule = .daily

    enum CodingKeys: String, CodingKey {
        case memberID, habitID, isSleep, linkedDay, unlinkedDay, showHistory, showBedtime, name, emoji, schedule
    }
    init(memberID: UUID, habitID: Habit.ID, isSleep: Bool, linkedDay: LocalDay, unlinkedDay: LocalDay? = nil,
         showHistory: Bool = true, showBedtime: Bool = false, name: String? = nil, emoji: String? = nil,
         schedule: Schedule = .daily) {
        self.memberID = memberID; self.habitID = habitID; self.isSleep = isSleep; self.linkedDay = linkedDay
        self.unlinkedDay = unlinkedDay; self.showHistory = showHistory; self.showBedtime = showBedtime
        self.name = name; self.emoji = emoji; self.schedule = schedule
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        memberID = try c.decode(UUID.self, forKey: .memberID)
        habitID = try c.decode(Habit.ID.self, forKey: .habitID)
        isSleep = try c.decode(Bool.self, forKey: .isSleep)
        linkedDay = try c.decode(LocalDay.self, forKey: .linkedDay)
        unlinkedDay = try c.decodeIfPresent(LocalDay.self, forKey: .unlinkedDay)
        showHistory = try c.decodeIfPresent(Bool.self, forKey: .showHistory) ?? true
        showBedtime = try c.decodeIfPresent(Bool.self, forKey: .showBedtime) ?? false
        name = try c.decodeIfPresent(String.self, forKey: .name)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji)
        schedule = (try? c.decodeIfPresent(Schedule.self, forKey: .schedule)) ?? .daily
    }
}

/// Anonymous, write-once record of a final group day (plan D4). No names, no habits.
struct FlameDay: Codable, Hashable {
    var day: LocalDay
    var countedMembers: Int
    var complete: Bool
}

/// A group is a set of people. Each member links their own habits.
struct FriendGroup: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var emoji = "👨‍👩‍👧"
    var createdAt: Date
    var createdDay: LocalDay
    var suggestedGoal: SuggestedGoal?
    var members: [Membership]
    var links: [GroupLink] = []
    var ledger: [FlameDay] = []
    var isDemo = false
    /// Set once the group is shared through iCloud (docs/SHARING_PLAN.md). Nil for a local-only group.
    var remote: RemoteGroup?

    func links(of member: UUID) -> [GroupLink] { links.filter { $0.memberID == member } }
}

struct AppData: Codable, Equatable {
    var version = 2
    var habits: [Habit] = []
    var groups: [FriendGroup] = []
    var results: [DayResult] = []
    /// Missed days already shown in the "did you forget?" prompt, per habit, so the sheet never repeats one (rule 4).
    var askedMissedDays: [String: [LocalDay]] = [:]
    /// Excused days and planned breaks (vacation, emergency, sick).
    var exceptions: [StreakException] = []
    /// Streak-save milestones already earned in the current run, per habit (the multiples of 7 reached).
    var earnedMilestones: [String: [Int]] = [:]
    /// The first day of the run those milestones belong to, per habit. A new run (after a lost streak) can earn again;
    /// a run kept alive by a save keeps its start, so its milestones are not earned twice.
    var earnedRunStart: [String: LocalDay] = [:]
    /// Days a streak save covered, per habit. Fed to the streak maths like an excused day (keeps the run, no count).
    var savedDays: [String: [LocalDay]] = [:]
    /// Saves ready to spend (0...3). One pool per user, shared by all habits, never shared with groups.
    var saveBalance = 0
    /// False for data from before streak saves: the first open marks existing streaks as already earned (no backfill).
    var savesInitialized = false
    /// Shared streaks: one goal done together, each person with their own habit (docs/SHARED_STREAKS_PLAN.md).
    var sharedStreaks: [SharedStreak] = []
    /// The move from people-groups to shared streaks (backup, one question, resumable cloud step).
    var groupsMigration: GroupMigrationState?
    /// P7 clean-up of old CKShare shared streaks: 0 to do, 1 done on this phone, 2 done in iCloud too.
    var legacySharingCleanup = 0
    /// P9: my photo records still to delete (left, removed, ended, expired while offline). Retried on each sync.
    var recordDeletes: [String] = []
    /// Streaks (id) whose keys wait until these of their record deletes worked (code review #7).
    var keyCleanups: [String: [String]] = [:]
    /// P9: people whose photos I hid (creator IDs), in every streak.
    var hiddenPhotoCreators: [String] = []
    /// The names they had when hidden (for Settings > Hidden people), and when the list last changed (newest wins).
    var hiddenPhotoNames: [String: String] = [:]
    var hiddenUpdatedAt: Date? = nil
    /// P9: the photo rules were shown and accepted once.
    var photoRulesAccepted = false
    /// Feed: when this phone first saw each item (the tab dot uses this, not the item's day, v2 #7), and when the Feed
    /// was last looked at.
    var feedFirstSeen: [String: Date] = [:]
    var feedSeenAt: Date? = nil
    /// When this phone switched to the 4 AM day (`DayClock.switchMoment`). Nil: not yet (midnight days).
    var dayStartFrom: Date? = nil
    /// Screen Time limit habits: the first tracked day, and days we could not judge (no access, monitor did not run), per habit.
    var screenLimitFrom: [String: LocalDay] = [:]
    var screenLimitPaused: [String: [LocalDay]] = [:]
    /// Habits switched to sleep later: the first night that is judged as a sleep night (older days stay plain check-ins).
    var sleepFrom: [String: LocalDay] = [:]

    /// The device owner. A fixed id so the owner is the same person in every group.
    static let meID = UUID(uuidString: "00000000-0000-0000-0000-00000000000E")!
    static let me = Member(id: meID, name: "Me")

    enum CodingKeys: String, CodingKey {
        case version, habits, groups, results, askedMissedDays, exceptions
        case earnedMilestones, earnedRunStart, savedDays, saveBalance, savesInitialized, sharedStreaks, groupsMigration
        case legacySharingCleanup, recordDeletes, keyCleanups, hiddenPhotoCreators, photoRulesAccepted, hiddenPhotoNames, hiddenUpdatedAt, feedFirstSeen, feedSeenAt
    }
    init() {}
    init(habits: [Habit] = [], groups: [FriendGroup] = [], results: [DayResult] = []) {
        self.habits = habits; self.groups = groups; self.results = results
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
        habits = try c.decodeIfPresent([Habit].self, forKey: .habits) ?? []
        groups = try c.decodeIfPresent([FriendGroup].self, forKey: .groups) ?? []
        results = try c.decodeIfPresent([DayResult].self, forKey: .results) ?? []
        askedMissedDays = try c.decodeIfPresent([String: [LocalDay]].self, forKey: .askedMissedDays) ?? [:]
        exceptions = try c.decodeIfPresent([StreakException].self, forKey: .exceptions) ?? []
        // Streak saves are absent for users from before the feature: they start at 0 (no backfill).
        earnedMilestones = try c.decodeIfPresent([String: [Int]].self, forKey: .earnedMilestones) ?? [:]
        earnedRunStart = try c.decodeIfPresent([String: LocalDay].self, forKey: .earnedRunStart) ?? [:]
        savedDays = try c.decodeIfPresent([String: [LocalDay]].self, forKey: .savedDays) ?? [:]
        saveBalance = min(StreakSaves.cap, max(0, try c.decodeIfPresent(Int.self, forKey: .saveBalance) ?? 0))
        savesInitialized = try c.decodeIfPresent(Bool.self, forKey: .savesInitialized) ?? false
        // Absent in files from before shared streaks. One bad entry does not lose the others.
        sharedStreaks = (try? c.decodeIfPresent([Lenient<SharedStreak>].self, forKey: .sharedStreaks))?.compactMap(\.value) ?? []
        legacySharingCleanup = (try? c.decodeIfPresent(Int.self, forKey: .legacySharingCleanup)) ?? 0
        recordDeletes = (try? c.decodeIfPresent([String].self, forKey: .recordDeletes)) ?? []
        keyCleanups = (try? c.decodeIfPresent([String: [String]].self, forKey: .keyCleanups)) ?? [:]
        hiddenPhotoCreators = (try? c.decodeIfPresent([String].self, forKey: .hiddenPhotoCreators)) ?? []
        photoRulesAccepted = (try? c.decodeIfPresent(Bool.self, forKey: .photoRulesAccepted)) ?? false
        hiddenPhotoNames = (try? c.decodeIfPresent([String: String].self, forKey: .hiddenPhotoNames)) ?? [:]
        hiddenUpdatedAt = try? c.decodeIfPresent(Date.self, forKey: .hiddenUpdatedAt)
        feedFirstSeen = (try? c.decodeIfPresent([String: Date].self, forKey: .feedFirstSeen)) ?? [:]
        feedSeenAt = try? c.decodeIfPresent(Date.self, forKey: .feedSeenAt)
        // Damaged: start over (the backup is written again and the question asked again), and say so in the log (#12).
        do { groupsMigration = try c.decodeIfPresent(GroupMigrationState.self, forKey: .groupsMigration) } catch {
            groupsMigration = nil
            Logger(subsystem: "FunStreak", category: "migration")
                .error("Damaged groups migration state, starting over: \(String(describing: error), privacy: .public)")
        }
    }
}

enum RosterState: String, Codable { case pending, approved, declined, removed, left }

/// One person in a shared group, as the group owner wrote it into the hub.
struct RosterEntry: Codable, Hashable {
    var userID: String
    var name: String
    var shareURL: String          // the URL of that person's own member zone
    var state: RosterState
    var joinedAt: Date
    var joinDay: LocalDay
    var timeZoneID: String
    var leftDay: LocalDay?
    /// Invite-only groups: the private inbox the owner opened for this invitee (state `.pending` until their hello).
    var inboxURL: String?
    /// Shared streaks: which stay this is (0 = first). A rejoin is a new stay (§15 #3).
    var stint: Int?
    /// Shared streaks: this person's earlier stays, so their past days keep counting as theirs after a rejoin.
    var previous: [RosterStint]?
}

struct RosterStint: Codable, Hashable {
    var joinDay: LocalDay
    var leftDay: LocalDay
    var stint: Int
}

/// What this phone needs to remember about a group that is shared through iCloud.
struct RemoteGroup: Codable, Hashable {
    enum Role: String, Codable { case owner, member, joiner }
    enum JoinState: String, Codable { case requested, approved, declined }

    var myUserID: String
    var ownerUserID: String
    var role: Role
    var joinState: JoinState = .approved
    var hubZone: ZoneRef?
    var hubShareURL: String?
    var myZone: ZoneRef
    var myShareURL: String
    /// Legacy (public-link doors, before invite-only): kept only so an upgraded phone can delete old doors / drop an old
    /// pending join. Never set by current code.
    var doorZone: ZoneRef?
    var doorZones: [ZoneRef] = []
    /// Owner: the private inboxes opened for invitees. Invitee: the inbox opened for me. (Optional: absent in old data.)
    var inboxes: [ZoneRef]?
    var inbox: ZoneRef?
    /// People invited on the hub who have not joined yet (pending acceptance, or accepted but not set up), for the
    /// "Invited, not joined yet" list. No ranking.
    var invitedNames: [String]?
    var acceptedZones: [ZoneRef] = []
    var roster: [RosterEntry] = []
    /// How many syncs in a row have not shown the hub. A destructive inference (hand-off, "I was removed") only fires
    /// at 2, so a single stale fetch after a crash or a cache loss never deletes anyone (review point 4).
    var hubMissingStreak = 0
    /// Member zones that were missing on the previous sync; a zone is only treated as "left" when it is missing twice
    /// in a row (review point 4).
    var zonesMissingOnce: [ZoneRef] = []
    /// Who this phone has added as a participant of its own member zone, cached so a reconcile need not fetch the share
    /// every time (review point 19).
    var myParticipants: [String] = []
    /// Set when this phone is no longer part of the group. The group stays on the phone, read-only, until it is forgotten.
    var endedReason: EndReason?
}

enum EndReason: String, Codable { case removed, ended, left }
