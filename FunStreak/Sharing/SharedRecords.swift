import CryptoKit
import Foundation

/// Record kinds, names and payloads for group sharing (docs/SHARING_PLAN.md §3.3-3.4).
/// Everything is stored as one JSON payload in the single CloudKit record type `FSRecord`.

enum Kind {
    static let group = "group"
    static let roster = "roster"
    static let doorInfo = "doorInfo"
    static let joinRequest = "joinRequest"
    static let decision = "decision"
    static let approval = "approval"
    static let decline = "decline"
    static let memberCard = "memberCard"
    static let heartbeat = "heartbeat"
    static let link = "link"
    static let result = "result"
    static let flameDay = "flameDay"
    static let handoff = "handoff"
    static let hubAnnounce = "hubAnnounce"
    static let end = "end"
    static let removalAck = "removalAck"
    /// A member's own excused days / planned break (new kind: older phones skip unknown kinds).
    static let exception = "exception"
}

/// One of a member's exceptions or planned breaks, published in their own zone. Only the reason icon and word are
/// shown to the group; the note travels only when the member chose to share it.
struct ExceptionPayload: Codable, Equatable {
    var id: UUID
    var habitID: UUID
    var startDay: LocalDay
    var endDay: LocalDay
    var reason: String      // ExceptionReason raw value; an unknown value is dropped on import
    var state: String       // ExceptionState raw value
    var note: String?       // present only when shared

    /// Validates a payload from another member's zone into a local exception owned by `owner`, or nil.
    func validated(owner: UUID, joinDay: LocalDay, today: LocalDay, now: Date) -> StreakException? {
        guard let reason = ExceptionReason(rawValue: reason), let state = ExceptionState(rawValue: state),
              startDay <= endDay, startDay.days(to: endDay) < ExceptionRules.maxBreakLength,
              startDay >= joinDay.adding(-400), endDay <= today.adding(ExceptionRules.maxBreakLeadDays + ExceptionRules.maxBreakLength)
        else { return nil }
        let clean = note.map { Limits.clean($0, max: 80) } ?? ""
        return StreakException(id: id, habitID: habitID, startDay: startDay, endDay: endDay, reason: reason, note: clean,
                               shareNote: note != nil, state: state, requestedAt: now, timeZoneID: "UTC", ownerID: owner)
    }
}

/// A stable short key for a person, safe inside zone and record names.
enum UserKey {
    static func hex(_ user: UserID) -> String {
        SHA256.hash(data: Data(user.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The same person gets the same local member ID on every phone.
    static func uuid(_ user: UserID) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(("funstreak:" + user).utf8)).prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// UNVERIFIED(U14): CloudKit accepts these zone names.
enum GroupZones {
    static func hub(_ gid: UUID) -> String { "hub-\(gid.uuidString.lowercased())" }
    static func door(_ gid: UUID, token: String) -> String { "door-\(gid.uuidString.lowercased())-\(token)" }
    static func member(_ gid: UUID, user: UserID) -> String { "m-\(gid.uuidString.lowercased())-\(UserKey.hex(user))" }
}

enum Names {
    static let group = "group"
    static let doorInfo = "door"
    static let card = "card"
    static let heartbeat = "heartbeat"
    static func roster(_ u: UserID) -> String { "roster-\(UserKey.hex(u))" }
    static func request(_ u: UserID) -> String { "req-\(UserKey.hex(u))" }
    static func decision(_ u: UserID) -> String { "dec-\(UserKey.hex(u))" }
    static func approval(_ u: UserID) -> String { "appr-\(UserKey.hex(u))" }
    static func decline(_ u: UserID) -> String { "decl-\(UserKey.hex(u))" }
    static func link(_ habit: UUID) -> String { "link-\(habit.uuidString.lowercased())" }
    static func result(_ habit: UUID, _ day: LocalDay) -> String { "res-\(habit.uuidString.lowercased())-\(day)" }
    static func flame(_ day: LocalDay) -> String { "flame-\(day)" }
    static let handoff = "handoff"
    static let hubAnnounce = "hub"
    static let end = "end"
    static func removalAck(_ u: UserID) -> String { "ack-\(UserKey.hex(u))" }
    static func exception(_ id: UUID) -> String { "exc-\(id.uuidString.lowercased())" }
}

struct GroupInfo: Codable, Equatable {
    var groupID: String
    var name: String
    var emoji: String
    var createdAt: Date
    var createdDay: LocalDay
    var goal: SuggestedGoal?
    var ownerUserID: String
}

/// All a person sees through a door link before they are let in.
struct DoorInfo: Codable, Equatable {
    var groupID: String
    var name: String
    var emoji: String
    var memberCount: Int
}

struct JoinRequest: Codable, Equatable {
    var userID: String
    var name: String
    var shareURL: String
    var timeZoneID: String
}

/// The owner's answer, written into the door zone where the joiner can read it.
struct Decision: Codable, Equatable {
    var userID: String
    var approved: Bool
    var hubURL: String?
}

/// A vote written by an approved member into their own zone. `userID` is the person being let in.
struct Vote: Codable, Equatable {
    var userID: String
    var by: String
    var at: Date
}

struct MemberCard: Codable, Equatable {
    var userID: String
    var name: String
    var joinDay: LocalDay
    var timeZoneID: String
}

struct HeartbeatPayload: Codable, Equatable {
    var days: [LocalDay]
}

struct LinkPayload: Codable, Equatable {
    var habitID: UUID
    var name: String
    var emoji: String
    var isSleep: Bool
    var linkedDay: LocalDay
    var unlinkedDay: LocalDay?
    var showHistory: Bool
    /// The habit's schedule, so a peer judges due days. Absent in records written before schedules -> every day.
    var schedule: Schedule?
}

struct ResultPayload: Codable, Equatable {
    var habitID: UUID
    var day: LocalDay
    var status: ResultStatus
    var updatedAt: Date
    var timeZoneID: String
    var settled: Bool
    /// A day kept by a streak save. Absent in records from before the feature, so an older peer reads `status`
    /// (a miss) — version-safe. A new peer treats the member as "not counted" for that group day.
    var saved: Bool?
}

struct HandoffPayload: Codable, Equatable { var newOwner: String }
struct HubAnnounce: Codable, Equatable { var groupID: String; var hubURL: String }
struct EndPayload: Codable, Equatable { var at: Date }
struct RemovalAck: Codable, Equatable { var userID: String }

enum SharedCodec {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func encode<T: Encodable>(_ value: T) -> Data { (try? encoder.encode(value)) ?? Data() }
    static func decode<T: Decodable>(_ data: Data, as type: T.Type = T.self) -> T? { try? decoder.decode(T.self, from: data) }
}

/// Caps on anything that arrives from another person's zone (review point 9). A member can write whatever they like into
/// their own zone, so the reader must bound every value before it is shown or kept.
enum Limits {
    static let recordsPerZone = 2000
    static let heartbeatDays = 60

    /// Trims a shown string: strips control and bidi-override characters, then caps the length.
    static func clean(_ text: String, max: Int) -> String {
        let stripped = text.unicodeScalars.filter { s in
            !(s.properties.isBidiControl || (s.value < 0x20 && s != "\n") || s == "\u{FEFF}")
        }
        return String(String.UnicodeScalarView(stripped).prefix(max))
    }

    /// An emoji from another person's zone: control and bidi characters stripped, then exactly one emoji grapheme
    /// (ZWJ sequences and flags pass whole). Anything else — text, several emojis, an overlong cluster — is cut to its
    /// first grapheme if that is an emoji, else replaced by `fallback`. Never cuts inside a cluster.
    static func emoji(_ text: String, fallback: String) -> String {
        let cleaned = clean(text, max: 64)
        guard let first = cleaned.first, let one = EmojiValidator.single(String(first)) else { return fallback }
        return one
    }

    /// A result day is plausible if it is not far in the future and not absurdly far before the person joined.
    static func plausibleDay(_ day: LocalDay, joinDay: LocalDay, today: LocalDay) -> Bool {
        day <= today.adding(1) && day >= joinDay.adding(-400)
    }

    /// Whether the local day has ended in the given time zone, so a "settled" claim for it is possible.
    static func dayHasEnded(_ day: LocalDay, tzID: String, now: Date) -> Bool {
        now >= day.end(in: TimeZone(identifier: tzID) ?? .current)
    }
}

/// Who takes over the hub when the owner is gone (plan D3): the oldest remaining approved member, ties by user ID.
/// Every phone computes the same answer from its own copy of the roster; only that person acts.
enum OwnerSuccession {
    static func next(roster: [RosterEntry], excluding: Set<UserID>) -> UserID? {
        roster.filter { $0.state == .approved && !excluding.contains($0.userID) }
            .min { ($0.joinedAt, $0.userID) < ($1.joinedAt, $1.userID) }?.userID
    }
}

/// Pure rules for letting someone in (plan D2, review points 18-19).
enum JoinDecisionRules {
    struct Ballot: Equatable {
        var by: UserID
        var at: Date
        var allow: Bool
    }

    /// The earliest ballot decides. If two are at the same time, a "no" wins (safer).
    static func decide(_ ballots: [Ballot]) -> Bool? {
        ballots.min { a, b in a.at != b.at ? a.at < b.at : (!a.allow && b.allow) }?.allow
    }

    /// A vote counts only if it sits in the zone of an approved member, was created and last changed by that same
    /// member (the server says so), and names that member as its author. Nobody can vote with someone else's name.
    static func isValidVote(record: BackendRecord, vote: Vote, approved: Set<UserID>) -> Bool {
        let owner = record.zone.owner
        return approved.contains(owner) && record.creator == owner && record.lastModifiedBy == owner && vote.by == owner
    }

    /// A join request counts only if the person who wrote it is the person it names.
    static func isGenuine(request: JoinRequest, record: BackendRecord) -> Bool {
        record.creator == request.userID && record.lastModifiedBy == request.userID
    }

    /// A member's own result (including a "saved" day) is honoured only when the record lives in that member's zone
    /// and was created and last modified by them. A `saved` claim forged by another member is rejected (the import
    /// only ever reads records whose creator and last modifier equal the zone owner).
    static func honorsResult(record: BackendRecord, owner: UserID) -> Bool {
        record.zone.owner == owner && record.creator == owner && record.lastModifiedBy == owner
    }
}
