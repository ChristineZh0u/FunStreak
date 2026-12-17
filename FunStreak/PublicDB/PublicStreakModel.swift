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
    /// Server time of the request, for "waiting since" (code review #13).
    var askedAt: Date? = nil
    /// This iCloud user was removed from this streak before: the owner sees a warning (code review #13).
    var wasRemoved: Bool? = nil
}

/// Owner: what the last "look for join requests" saw, shown on the group screen so a miss is never silent.
struct RequestCheck: Codable, Hashable {
    var at: Date
    /// Records under the join tag (the owner's own invite included), and why some were not shown.
    var listed = 0
    var shown = 0
    var skippedUnreadable = 0
    var skippedOther = 0
    /// A failed step, in plain words (nil when the check worked). `push` is a failed push subscription.
    var error: String? = nil
    var push: String? = nil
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
    /// Member: when the owner's hub was first seen missing (takeover needs 24 h of it, code review #5).
    var hubMissingSince: Date? = nil
    /// Owner: last check whether the successor took over (code review #6).
    var replacedCheckedAt: Date? = nil
    /// Owner: the request listing hit its cap (a flood under the join tag, code review #4). The UI suggests a reset.
    var requestsFlooded = false
    var requestCheck: RequestCheck? = nil
    /// Joiner: when I asked (a request that waits 30 days, or 7 days with no invite visible, ends, code review #12).
    var requestedAt: Date? = nil
    var inviteMissingSince: Date? = nil
    /// Feed F3: my likes (the source of truth on this phone), my reactions record and its generation, unsent changes.
    var myLikes: [String: FeedLike] = [:]
    var reactRecordName: String? = nil
    var reactGen: Int? = nil
    var reactPending = false
    /// The nudges I sent (friend -> day), today and yesterday only. Sent in my reactions record.
    var myNudges: [String: LocalDay] = [:]
    /// Join notifications (docs/NOTIFY_JOIN_PLAN.md): owner: the tag join requests are saved under (kept, because a link reset
    /// changes it and the keys may be gone at clean-up) and the names of the answer records I wrote; joiner: my two answer tags.
    var requestTag: String? = nil
    /// Joiner: the sealed request that has not been sent yet (saved before sending, so a kill cannot lose the keys).
    var pendingRequest: Data? = nil
    var answerRecords: [String] = []
    var answerTags: [String] = []
    /// Feed comments: my comments (the source of truth on this phone), my comments record, its generation, unsent changes.
    var myComments: [String: FeedComment] = [:]
    var commentRecordName: String? = nil
    var commentGen: Int? = nil
    var commentPending = false
    /// P9: my photo records for this streak (kept until deleted), the newest listed in my member record.
    var myPhotos: [PhotoRef] = []
    /// When I left (for the 30-day clean-up cap) and when the owner ended it (the hub stays 30 more days).
    var leftAt: Date? = nil
    var endedAt: Date? = nil

    var isOwner: Bool { myUserID == ownerUserID }

    init(myUserID: UserID, ownerUserID: UserID, ownerSigningKey: Data, ownerName: String? = nil, joinTag: String,
         joinState: JoinState, roster: [PublicMember] = [], myRecordName: String, hubRecordName: String? = nil,
         inviteRecordName: String? = nil, requestRecordName: String? = nil) {
        self.myUserID = myUserID; self.ownerUserID = ownerUserID; self.ownerSigningKey = ownerSigningKey
        self.ownerName = ownerName; self.joinTag = joinTag; self.joinState = joinState; self.roster = roster
        self.myRecordName = myRecordName; self.hubRecordName = hubRecordName; self.inviteRecordName = inviteRecordName
        self.requestRecordName = requestRecordName
    }

    private enum CodingKeys: String, CodingKey {
        case myUserID, ownerUserID, ownerSigningKey, ownerName, joinTag, generation, epoch, inviteEpoch, joinState, roster,
             requests, declined, myRecordName, hubRecordName, inviteRecordName, requestRecordName, publishedDigest,
             hubNames, hubClosedAt, nextHubName, generationMovedAt, myPhotos, leftAt, endedAt,
             hubMissingSince, replacedCheckedAt, requestsFlooded, requestedAt, inviteMissingSince, requestCheck,
             myLikes, reactRecordName, reactGen, reactPending, myNudges, myComments, commentRecordName, commentGen, commentPending,
             requestTag, answerRecords, answerTags, pendingRequest
    }

    /// Fields added after the first public-DB build are optional in the file, so an older copy still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        myUserID = try c.decode(UserID.self, forKey: .myUserID)
        ownerUserID = try c.decode(UserID.self, forKey: .ownerUserID)
        ownerSigningKey = try c.decode(Data.self, forKey: .ownerSigningKey)
        ownerName = try c.decodeIfPresent(String.self, forKey: .ownerName)
        joinTag = try c.decode(String.self, forKey: .joinTag)
        generation = try c.decodeIfPresent(Int.self, forKey: .generation) ?? 1
        epoch = try c.decodeIfPresent(Int.self, forKey: .epoch) ?? 0
        inviteEpoch = try c.decodeIfPresent(Int.self, forKey: .inviteEpoch) ?? 0
        joinState = try c.decode(JoinState.self, forKey: .joinState)
        roster = try c.decodeIfPresent([PublicMember].self, forKey: .roster) ?? []
        requests = try c.decodeIfPresent([PublicJoinRequest].self, forKey: .requests) ?? []
        declined = try c.decodeIfPresent([Data].self, forKey: .declined) ?? []
        myRecordName = try c.decode(String.self, forKey: .myRecordName)
        hubRecordName = try c.decodeIfPresent(String.self, forKey: .hubRecordName)
        inviteRecordName = try c.decodeIfPresent(String.self, forKey: .inviteRecordName)
        requestRecordName = try c.decodeIfPresent(String.self, forKey: .requestRecordName)
        publishedDigest = try c.decodeIfPresent(String.self, forKey: .publishedDigest)
        hubNames = (try? c.decodeIfPresent([Int: String].self, forKey: .hubNames)) ?? [:]
        hubClosedAt = (try? c.decodeIfPresent([Int: Date].self, forKey: .hubClosedAt)) ?? [:]
        nextHubName = try? c.decodeIfPresent(String.self, forKey: .nextHubName)
        generationMovedAt = try? c.decodeIfPresent(Date.self, forKey: .generationMovedAt)
        myPhotos = (try? c.decodeIfPresent([PhotoRef].self, forKey: .myPhotos)) ?? []
        leftAt = try? c.decodeIfPresent(Date.self, forKey: .leftAt)
        endedAt = try? c.decodeIfPresent(Date.self, forKey: .endedAt)
        hubMissingSince = try? c.decodeIfPresent(Date.self, forKey: .hubMissingSince)
        replacedCheckedAt = try? c.decodeIfPresent(Date.self, forKey: .replacedCheckedAt)
        requestsFlooded = (try? c.decodeIfPresent(Bool.self, forKey: .requestsFlooded)) ?? false
        requestedAt = try? c.decodeIfPresent(Date.self, forKey: .requestedAt)
        requestCheck = try? c.decodeIfPresent(RequestCheck.self, forKey: .requestCheck)
        inviteMissingSince = try? c.decodeIfPresent(Date.self, forKey: .inviteMissingSince)
        myLikes = (try? c.decodeIfPresent([String: FeedLike].self, forKey: .myLikes)) ?? [:]
        reactRecordName = try? c.decodeIfPresent(String.self, forKey: .reactRecordName)
        reactGen = try? c.decodeIfPresent(Int.self, forKey: .reactGen)
        reactPending = (try? c.decodeIfPresent(Bool.self, forKey: .reactPending)) ?? false
        myNudges = (try? c.decodeIfPresent([String: LocalDay].self, forKey: .myNudges)) ?? [:]
        myComments = (try? c.decodeIfPresent([String: FeedComment].self, forKey: .myComments)) ?? [:]
        commentRecordName = try? c.decodeIfPresent(String.self, forKey: .commentRecordName)
        commentGen = try? c.decodeIfPresent(Int.self, forKey: .commentGen)
        commentPending = (try? c.decodeIfPresent(Bool.self, forKey: .commentPending)) ?? false
        requestTag = try? c.decodeIfPresent(String.self, forKey: .requestTag)
        pendingRequest = try? c.decodeIfPresent(Data.self, forKey: .pendingRequest)
        answerRecords = (try? c.decodeIfPresent([String].self, forKey: .answerRecords)) ?? []
        answerTags = (try? c.decodeIfPresent([String].self, forKey: .answerTags)) ?? []
    }
}

/// P9: one photo record, as its writer lists it in their member record.
struct PhotoRef: Codable, Hashable {
    var day: LocalDay
    var name: String
    var gen: Int
    /// A check-in post can be edited (same record): readers fetch the box again when this number changes. Published.
    var rev: Int? = nil
    /// My own copy only (never published; readers read these from the sealed record): the short note, and whether the post has a
    /// photo (nil or true = yes; false = a note without a photo).
    var caption: String? = nil
    var image: Bool? = nil
    /// When the post was first made (kept through edits). Published, so others show the same time. Nil in posts from before
    /// build 143: then readers use the record's time, and my own phone the time it first saw the post.
    var at: Date? = nil
    /// Changed after it was posted (Edit caption / Change photo on the post). Published and optional: older builds ignore it.
    var edited: Bool? = nil

    /// What goes into my member record: no note text, no photo flag.
    var published: PhotoRef { PhotoRef(day: day, name: name, gen: gen, rev: rev, at: at, edited: edited) }

    /// The time to show for another member's post: the published `at` when it is plausible (not after the record was saved,
    /// at most 3 days before it), else the record's time.
    static func shownTime(_ ref: PhotoRef, recordTime: Date) -> Date {
        guard let a = ref.at, a <= recordTime, a >= recordTime.addingTimeInterval(-3 * 86_400) else { return recordTime }
        return a
    }
}

/// P9: inside a photo record's `box` (sealed). The full photo is in `photoData`, sealed separately.
struct PhotoPayload: Codable, Equatable {
    var streakID: String
    var signingKey: Data
    var day: LocalDay
    var thumb: Data                 // empty for a note without a photo
    /// The short note under a check-in (at most 140 characters). Sealed here with the photo, so no new field or record type.
    var caption: String? = nil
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

    static let invite = "invite", request = "join", hub = "hub", member = "member", react = "react", comment = "cmt", answer = "ans"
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
    /// P9 key chain: older keys still needed for photos (by generation), each sealed under this hub's key.
    var keyChain: [String: Data]? = nil
    /// When each older generation closed, so a new owner after a hand-off can build the key chain (code review #22).
    var closedAt: [String: Date]? = nil
}

struct MemberPayload: Codable, Equatable {
    var streakID: String
    var signingKey: Data
    var link: StreakLinkPayload
    var heartbeat: [LocalDay]
    var results: [ResultPayload]
    var exceptions: [ExceptionPayload]
    var leftDay: LocalDay? = nil
    /// P9: my newest photo records (at most `photoListMax`).
    var photos: [PhotoRef]? = nil
    /// Feed F1: my milestone facts (optional; older builds ignore it).
    var feed: FeedMarks? = nil
    /// D2/D7: my own target, each change from my local day of the change (optional; build 141 on). Its presence also
    /// tells the owner this member runs a build that knows the majority rule (hand-off guard).
    var target: [SharedStreakGoal.TargetChange]? = nil
    /// My profile picture, 1...30 (optional; build 144 on). Only the people in this group can open the record.
    var avatar: Int? = nil
}

/// Feed F3: one like. `v` decides between versions (higher wins, an unlike wins a tie); `at` is for display only, so a
/// wrong clock cannot flip a like (feed review #8).
struct FeedLike: Codable, Hashable {
    var on: Bool
    var v: Int
    var at: Date
    var itemDay: LocalDay

    static func merge(_ a: [String: FeedLike], _ b: [String: FeedLike]) -> [String: FeedLike] {
        a.merging(b) { x, y in x.v != y.v ? (x.v > y.v ? x : y) : (x.on ? y : x) }
    }
}

/// Feed comments: one comment. Never edited: a delete is a tombstone (`deleted`, no text), and a tombstone wins a merge.
struct FeedComment: Codable, Hashable {
    var item: String
    var text: String?
    var at: Date                // for display and order only
    var itemDay: LocalDay
    var deleted: Bool = false

    static func merge(_ a: [String: FeedComment], _ b: [String: FeedComment]) -> [String: FeedComment] {
        a.merging(b) { x, y in x.deleted ? x : (y.deleted ? y : x) }
    }
}

/// Inside a comments record's box (its own tag and kind `cmt`).
struct CommentsPayload: Codable, Equatable {
    var streakID: String
    var signingKey: Data
    var comments: [String: FeedComment]
}

/// Inside a reactions record's box.
struct ReactionsPayload: Codable, Equatable {
    var streakID: String
    var signingKey: Data
    var likes: [String: FeedLike]
    /// Nudges I sent: the friend's user ID and the day (docs/GROUPS_VS_PERSONAL_DESIGN.md 13). Optional, so older builds
    /// read and write the record without it (they simply never show a nudge).
    var nudges: [String: LocalDay]? = nil
}
