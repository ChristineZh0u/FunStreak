import Foundation

struct Habit: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var sleep: SleepSettings?   // set for a Sleep habit. Daily only in v1.
}

struct Member: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String

    /// The owner is stored as "Me" but shown in the chosen app language.
    var displayName: String { id == AppData.meID ? tr("Me") : name }
}

/// `none` is stored on purpose: an un-check is a real change that must win a merge (plan §3.7).
enum ResultStatus: String, Codable { case none, done, passed, failed }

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

    var isSuccess: Bool { status == .done || status == .passed }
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

    func links(of member: UUID) -> [GroupLink] { links.filter { $0.memberID == member } }
}

struct AppData: Codable, Equatable {
    var version = 2
    var habits: [Habit] = []
    var groups: [FriendGroup] = []
    var results: [DayResult] = []

    /// The device owner. A fixed id so the owner is the same person in every group.
    static let meID = UUID(uuidString: "00000000-0000-0000-0000-00000000000E")!
    static let me = Member(id: meID, name: "Me")
}
