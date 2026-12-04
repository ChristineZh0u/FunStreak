import Foundation

/// Plan B P3 (docs/PUBLIC_DB_PLAN.md V2): what a phone remembers about a public-DB shared streak, and what each record
/// carries inside its sealed box. Keys are never here: they live in the KeyStore.

/// One person as the owner wrote them into the signed hub.
struct PublicMember: Codable, Hashable {
    var userID: UserID          // the server's creator ID of their records
    var name: String
    var signingKey: Data
    var agreementKey: Data
    var state: RosterState
    var joinedAt: Date
    var joinDay: LocalDay
    var timeZoneID: String
    var leftDay: LocalDay? = nil
    var stint: Int = 0
}

/// A join request the owner has opened and not answered yet.
struct PublicJoinRequest: Codable, Hashable {
    var userID: UserID
    var name: String
    var signingKey: Data
    var agreementKey: Data
    var joinDay: LocalDay
    var timeZoneID: String
    var recordName: String
}

struct PublicShare: Codable, Hashable {
    /// `leaving`: I left; my tombstone is out and I wait for the owner's hub to show it, then clean up (or 30 days).
    /// `removed` / `ended`: a read-only copy stays on this phone; nothing is published any more.
    enum JoinState: String, Codable { case requested, joined, declined, leaving, removed, ended }

    var myUserID: UserID
    /// Pinned at share/join time: the owner's iCloud ID (creator of the invite) and signing key (from the link).
    var ownerUserID: UserID
    var ownerSigningKey: Data
    /// The owner's name from the invite, for "Waiting for Sam to let you in" before the hub is readable.
    var ownerName: String? = nil
    var joinTag: String
    var generation: Int = 1
    /// The highest signed hub epoch accepted so far. An older or equal epoch from anyone is ignored.
    var epoch: Int = 0
    var inviteEpoch: Int = 0
    var joinState: JoinState
    var roster: [PublicMember] = []
    /// Owner only: requests waiting for Yes/No, and the people who got No.
    var requests: [PublicJoinRequest] = []
    var declined: [Data] = []
    /// My record names (random, review finding 5). The owner also has the hub and invite records.
    var myRecordName: String
    var hubRecordName: String? = nil
    var inviteRecordName: String? = nil
    var requestRecordName: String? = nil
    /// Hash of what I published last, so an unchanged member record is not sent again.
    var publishedDigest: String? = nil
    /// Owner: my hub record per generation, so the last 3 can be kept and older ones deleted (plan V2.4).
    var hubNames: [Int: String] = [:]
    /// Owner: when each generation was closed by a rotation. A closed hub goes only when it is past the last 3 AND 30
    /// days old, so a phone that missed it can still walk forward instead of seeing "owner hub gone" (takeover).
    var hubClosedAt: [Int: Date] = [:]
    /// Owner, during a rotation: the next generation's hub record name, saved before any write so a retry after a
    /// failed save rewrites the same records instead of leaving a second hub behind.
    var nextHubName: String? = nil
    /// Member: when I last moved to a new key. A hub not visible yet right after a move is lag, not a gone owner.
    var generationMovedAt: Date? = nil
    /// When I left (for the 30-day clean-up cap) and when the owner ended it (the hub stays 30 more days).
    var leftAt: Date? = nil
    var endedAt: Date? = nil

    var isOwner: Bool { myUserID == ownerUserID }
}

/// What a link holder (before approval) may see: only what the owner chose to put in the invite.
struct PendingPublicJoin: Equatable, Identifiable {
    var id: UUID { streakID }
    var streakID: UUID
    var goal: SharedStreakGoal
    var createdDay: LocalDay
    var ownerUserID: UserID
    var ownerAgreementKey: Data
    var ownerName: String
    var link: JoinLink
}

// MARK: Payloads (inside boxes)

/// The outer shape of every `SSBox.box`. `k` names the kind so a reader knows how to open `body`.
/// shortcut: the kind is visible (hub vs member vs invite vs request); the plan's metadata note (3.4) covers it.
struct PublicEnvelope: Codable, Equatable {
    var k: String
    var body: Data

    static let invite = "invite", request = "join", hub = "hub", member = "member"
}

struct InvitePayload: Codable, Equatable {
    var streakID: String
    var goal: SharedGoalPayload
    var ownerAgreementKey: Data
    var ownerName: String
    /// The streak key wrapped for each approved joiner, by their signing key (base64url). Only they can open theirs.
    var wraps: [String: Data] = [:]
    /// Signing keys (base64url) of people who got No.
    var declined: [String] = []
}

struct JoinRequestPayload: Codable, Equatable {
    var streakID: String
    var name: String
    var signingKey: Data
    var agreementKey: Data
    var joinDay: LocalDay
    var timeZoneID: String
}

struct HubPayload: Codable, Equatable {
    var streakID: String
    var goal: SharedGoalPayload
    var roster: [PublicMember]
    var periods: PeriodRunsPayload
    /// The streak key wrapped for every approved member (rotation, P6).
    var wraps: [String: Data] = [:]
    /// Hand-off: the old owner's signed hub names the next owner. Readers then pin that key and iCloud ID.
    var successorKey: Data? = nil
    var successorUserID: UserID? = nil
    /// Rotation (P6): this generation is closed; the next key, wrapped for each remaining member by signing key.
    var nextGeneration: Int? = nil
    var nextWraps: [String: Data] = [:]
}

struct MemberPayload: Codable, Equatable {
    var streakID: String
    var signingKey: Data
    var link: StreakLinkPayload
    var heartbeat: [LocalDay]
    var results: [ResultPayload]
    var exceptions: [ExceptionPayload]
    var leftDay: LocalDay? = nil
}
