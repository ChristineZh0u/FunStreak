import Foundation

/// The seam between the group logic and the cloud (docs/SHARING_PLAN.md §3.4, §8).
/// `InMemoryCloud` (tests) and `CloudKitBackend` (the app) both implement it, so every group rule runs in unit tests
/// without an iCloud account. All CloudKit-specific guesses live in `CloudKitBackend.swift` and are listed in
/// docs/UNVERIFIED.md.

/// A CloudKit user record name, for example "_a1b2c3...". The same user has the same ID on every phone.
typealias UserID = String

/// A record zone and who owns it. Zones are owned by exactly one person, who is the only one who can always write to them.
struct ZoneRef: Hashable, Codable, CustomStringConvertible {
    var name: String
    var owner: UserID
    var description: String { "\(name)@\(owner)" }
}

enum SharePermission: String, Codable, Comparable {
    case none, readOnly, readWrite
    private var rank: Int { self == .none ? 0 : (self == .readOnly ? 1 : 2) }
    static func < (a: SharePermission, b: SharePermission) -> Bool { a.rank < b.rank }
}

/// What a caller wants saved. The backend adds who wrote it and when.
struct RecordDraft: Hashable {
    var zone: ZoneRef
    var name: String
    var kind: String
    var payload: Data
}

/// A record as read back. `creator` and `lastModifiedBy` are set by the server, so a client cannot forge them
/// (docs review point 18; UNVERIFIED on a device, see M0 step 7).
struct BackendRecord: Hashable {
    var zone: ZoneRef
    var name: String
    var kind: String
    var payload: Data
    var creator: UserID
    var lastModifiedBy: UserID
    var modifiedAt: Date
}

struct ParticipantInfo: Hashable {
    var userID: UserID
    var permission: SharePermission
    var accepted: Bool
    /// True when the owner added this person (a private participant). False when they joined by a public link.
    /// Only invited participants survive the public permission being set to `.none`.
    var invited: Bool = false
    /// A name or the email/phone the owner used, for "Invited, not joined yet". Nil when unknown.
    var displayName: String? = nil
}

enum BackendAccountStatus: Equatable {
    case available(UserID)
    case noAccount
    case restricted
    case unavailable   // temporarily, for example no network
}

enum SyncUpdate: Equatable {
    case recordsChanged(Set<ZoneRef>)
    case zonesRemoved(Set<ZoneRef>)
    /// The signed-in iCloud user changed. `currentUser` is nil on sign-out. The app keeps groups whose `myUserID`
    /// still matches (a first launch or a restore is not a switch), and drops the rest (review point 16).
    case accountChanged(currentUser: UserID?)
}

enum BackendError: Error, Equatable {
    case notSignedIn
    case offline             // network or temporary iCloud trouble: retry later
    case rateLimited
    case quota               // the owner's iCloud storage is full
    case zoneNotFound(ZoneRef)
    case permissionDenied(ZoneRef)
    case alreadyShared(ZoneRef)
    case notShared(ZoneRef)
    case notInvited          // a private share can only be accepted by people the owner added
    case lookupFailed(UserID) // the person could not be found to add as a participant
    case invalidShareURL
    case notOwner(ZoneRef)
    case serverRecordChanged(ZoneRef, String)   // a save hit a stale tag; retry after merge
    /// The Production schema is missing a type or field this build writes ("Cannot create new type ... in production
    /// schema"). Only a schema deploy (or an app update) fixes it.
    case schemaNotReady
    case other(String)

    /// True for errors that go away on their own; the caller should retry later and stay quiet in the UI.
    var isTransient: Bool {
        switch self {
        case .offline, .rateLimited: true
        default: false
        }
    }
}

protocol SharingBackend: AnyObject {
    // MARK: Account
    func accountStatus() async -> BackendAccountStatus
    func currentUser() async throws -> UserID
    /// Pushes and fetch results. Pushes are hints: always call `sync()` after one.
    var updates: AsyncStream<SyncUpdate> { get }

    // MARK: Zones and records
    /// Creates a zone in my own database if it is not there yet.
    func ensureZone(_ name: String) async throws -> ZoneRef
    /// Owner only. People the zone was shared with lose it on their next sync.
    func deleteZone(_ zone: ZoneRef) async throws
    /// Writes records. Throws `permissionDenied` when I may not write to that zone (read-only participant).
    func save(_ drafts: [RecordDraft]) async throws
    func delete(_ names: [String], in zone: ZoneRef) async throws
    /// Sends my queued changes, then fetches what changed on the server.
    func sync() async throws

    // MARK: Reading (from the local copy that `sync()` keeps up to date)
    func visibleZones() async -> [ZoneRef]
    func records(in zone: ZoneRef) async -> [BackendRecord]

    // MARK: Sharing (docs: CKShare, one share per zone)
    func createShare(zone: ZoneRef, publicPermission: SharePermission, title: String) async throws -> URL
    func shareURL(for zone: ZoneRef) async -> URL?
    func setPublicPermission(_ permission: SharePermission, zone: ZoneRef) async throws
    func participants(of zone: ZoneRef) async throws -> [ParticipantInfo]
    /// Owner only. Adding someone sends them nothing: they still need the URL (docs review point 4).
    func addParticipant(_ user: UserID, to zone: ZoneRef, permission: SharePermission) async throws
    /// Owner only. Finds an iCloud user by email address or phone number and adds them as a private participant.
    /// Throws `.lookupFailed` when nobody uses iCloud with that email or phone. In the app the system sharing sheet does
    /// this; the method exists for tests and the spike. Returns the person's user ID.
    @discardableResult
    func addParticipant(lookup: String, to zone: ZoneRef, permission: SharePermission) async throws -> UserID
    func removeParticipant(_ user: UserID, from zone: ZoneRef) async throws
    /// Reads a share's metadata without accepting it: which zone it is and who owns it. Used to refuse a forged
    /// pointer before any of its data enters this phone (review point 10).
    func peekShare(_ url: URL) async throws -> ZoneRef
    /// Fetches the share's metadata and accepts it. The zone then shows up in `visibleZones()`.
    func acceptShare(_ url: URL) async throws -> ZoneRef
    /// Every zone this phone owns in its private database (not the ones shared with it). For a full wipe (review point 34).
    func ownedZones() async throws -> [ZoneRef]
    /// A participant leaves a share (not the owner).
    func leave(zone: ZoneRef) async throws
}
