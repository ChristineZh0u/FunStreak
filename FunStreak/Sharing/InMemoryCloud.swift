import Foundation

/// A fake iCloud that behaves like the CloudKit rules we depend on, so group logic can be tested without devices:
/// - every zone has one owner; only the owner creates, deletes and shares it;
/// - one share per zone; a private share can only be accepted by people the owner added;
/// - a share with a public permission can be accepted by anyone with the URL;
/// - a read-only participant's write is refused by the "server";
/// - every phone reads from its own local copy, which only changes when that phone syncs (delayed delivery);
/// - a phone can be offline: its writes queue and its sync fails;
/// - deleting a zone, removing a participant or leaving a share makes the zone vanish on the other phone's next sync.
/// Each rule is a guess taken from Apple's docs until a device checks it (docs/UNVERIFIED.md).
final class InMemoryCloud {
    struct ServerShare {
        var url: URL
        var publicPermission: SharePermission
        var participants: [UserID: ParticipantInfo]
    }

    struct ServerZone {
        var records: [String: BackendRecord] = [:]
        var share: ServerShare?
    }

    private(set) var zones: [ZoneRef: ServerZone] = [:]
    var now: () -> Date
    private var shareCounter = 0
    private let lock = NSRecursiveLock()

    /// Writes by non-owners that the server refused, for tests to inspect.
    private(set) var refusedWrites: [(user: UserID, zone: ZoneRef, name: String)] = []
    /// Every participant an owner took off a share, in order, for tests to inspect.
    fileprivate(set) var removedParticipants: [(zone: ZoneRef, user: UserID)] = []

    // Fault injection (review section C): make the fake as harsh as real CloudKit for a test.
    /// User IDs that `addParticipant` cannot find (U15). Raises `.lookupFailed`.
    var unknownUsers: Set<UserID> = []
    /// Who uses iCloud with which email or phone (lower-cased). `addParticipant(lookup:)` fails for anything else, like
    /// CloudKit's participant lookup does for someone without iCloud on that address (U31).
    var directory: [String: UserID] = [:]
    /// When >= 0, a write to any zone fails once with this error, then clears (quota, rate limit).
    var failNextWrite: BackendError?
    /// A hard storage cap: once this many records exist across all zones, further writes raise `.quota`.
    var recordLimit = Int.max
    /// When true, `acceptShare` succeeds but the zone's records only appear after the next `sync` (F4).
    var delayAcceptedRecords = false

    private var totalRecords: Int { zones.values.reduce(0) { $0 + $1.records.count } }

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    func backend(for user: UserID?) -> InMemoryBackend { InMemoryBackend(cloud: self, user: user) }

    // MARK: Server rules (used by the backends)

    fileprivate func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    /// What `user` may do in `zone`: owner = read-write, accepted participant = their permission, else nil.
    func permission(of user: UserID, in zone: ZoneRef) -> SharePermission? {
        locked {
            guard let z = zones[zone] else { return nil }
            if zone.owner == user { return .readWrite }
            if let p = z.share?.participants[user], p.accepted { return p.permission }
            return nil
        }
    }

    fileprivate func createZone(_ zone: ZoneRef) { locked { if zones[zone] == nil { zones[zone] = ServerZone() } } }

    fileprivate func removeZone(_ zone: ZoneRef) { locked { zones[zone] = nil } }

    /// For tests: delete a zone on the server out of band (simulates the user clearing app data in iCloud).
    func forceRemoveZone(_ zone: ZoneRef) { removeZone(zone) }

    fileprivate func write(_ d: RecordDraft, by user: UserID) throws {
        try locked {
            if let injected = failNextWrite { failNextWrite = nil; throw injected }
            guard zones[d.zone] != nil else { throw BackendError.zoneNotFound(d.zone) }
            guard let p = permission(of: user, in: d.zone), p == .readWrite else {
                refusedWrites.append((user, d.zone, d.name))
                throw BackendError.permissionDenied(d.zone)
            }
            if zones[d.zone]!.records[d.name] == nil && totalRecords >= recordLimit { throw BackendError.quota }
            let old = zones[d.zone]!.records[d.name]
            zones[d.zone]!.records[d.name] = BackendRecord(
                zone: d.zone, name: d.name, kind: d.kind, payload: d.payload,
                creator: old?.creator ?? user, lastModifiedBy: user, modifiedAt: now())
        }
    }

    fileprivate func erase(_ name: String, in zone: ZoneRef, by user: UserID) throws {
        try locked {
            guard zones[zone] != nil else { throw BackendError.zoneNotFound(zone) }
            guard permission(of: user, in: zone) == .readWrite else { throw BackendError.permissionDenied(zone) }
            zones[zone]!.records[name] = nil
        }
    }

    fileprivate func share(_ zone: ZoneRef, by user: UserID, publicPermission: SharePermission) throws -> URL {
        try locked {
            guard zones[zone] != nil else { throw BackendError.zoneNotFound(zone) }
            guard zone.owner == user else { throw BackendError.notOwner(zone) }
            guard zones[zone]!.share == nil else { throw BackendError.alreadyShared(zone) }
            shareCounter += 1
            let url = URL(string: "https://fake.icloud/share/\(shareCounter)-\(zone.name)")!
            zones[zone]!.share = ServerShare(url: url, publicPermission: publicPermission, participants: [:])
            return url
        }
    }

    fileprivate func editShare(_ zone: ZoneRef, by user: UserID, _ change: (inout ServerShare) -> Void) throws {
        try locked {
            guard zones[zone] != nil else { throw BackendError.zoneNotFound(zone) }
            guard zone.owner == user else { throw BackendError.notOwner(zone) }
            guard var s = zones[zone]!.share else { throw BackendError.notShared(zone) }
            let wasPublic = s.publicPermission
            change(&s)
            // Real CloudKit drops every public participant when publicPermission becomes .none
            // (CKShare.publicPermission). The ones who joined by the link had no invitation, so they are removed.
            if wasPublic != .none && s.publicPermission == .none {
                s.participants = s.participants.filter { $0.value.invited }
            }
            zones[zone]!.share = s
        }
    }

    fileprivate func accept(_ url: URL, by user: UserID) throws -> ZoneRef {
        try locked {
            guard let (ref, z) = zones.first(where: { $0.value.share?.url == url }), var s = z.share else {
                throw BackendError.invalidShareURL
            }
            if ref.owner == user { return ref }
            if var p = s.participants[user] {
                p.accepted = true
                s.participants[user] = p
            } else if s.publicPermission != .none {
                // Joined by the public link: not invited, so they go when the link is set to .none.
                s.participants[user] = ParticipantInfo(userID: user, permission: s.publicPermission, accepted: true, invited: false)
            } else {
                throw BackendError.notInvited
            }
            zones[ref]!.share = s
            return ref
        }
    }

    /// The share's participants, readable by the owner and accepted participants only (a stranger with the URL sees
    /// nothing), like a participant fetching the CKShare from their shared database (U32).
    fileprivate func participantList(_ zone: ZoneRef, for user: UserID) throws -> [ParticipantInfo] {
        try locked {
            guard let z = zones[zone] else { throw BackendError.zoneNotFound(zone) }
            guard permission(of: user, in: zone) != nil else { throw BackendError.permissionDenied(zone) }
            return (z.share?.participants.values).map { Array($0) } ?? []
        }
    }

    fileprivate func leaveShare(_ zone: ZoneRef, user: UserID) {
        locked {
            guard zones[zone]?.share != nil else { return }
            zones[zone]!.share!.participants[user] = nil
        }
    }

    /// Zones `user` can read right now.
    fileprivate func readable(by user: UserID) -> [ZoneRef: ServerZone] {
        locked { zones.filter { permission(of: user, in: $0.key) != nil } }
    }

    fileprivate func shareZone(_ url: URL) throws -> ZoneRef {
        try locked {
            guard let ref = zones.first(where: { $0.value.share?.url == url })?.key else { throw BackendError.invalidShareURL }
            return ref
        }
    }

    fileprivate func allZones() -> [ZoneRef] { locked { Array(zones.keys) } }
}

final class InMemoryBackend: SharingBackend {
    private let cloud: InMemoryCloud
    private(set) var user: UserID?

    /// This phone's local copy, filled by `sync()` and by its own writes.
    private var cache: [ZoneRef: [String: BackendRecord]] = [:]
    private var queued: [QueuedWrite] = []
    private var continuation: AsyncStream<SyncUpdate>.Continuation?
    let updates: AsyncStream<SyncUpdate>

    /// While offline, writes queue and `sync()` fails.
    var isOffline = false
    /// Errors of queued writes the server refused when they were finally sent.
    private(set) var failedQueuedWrites: [BackendError] = []

    private enum QueuedWrite {
        case save(RecordDraft)
        case delete(String, ZoneRef)
    }

    init(cloud: InMemoryCloud, user: UserID?) {
        self.cloud = cloud
        self.user = user
        var c: AsyncStream<SyncUpdate>.Continuation!
        updates = AsyncStream { c = $0 }
        continuation = c
    }

    /// Signs this phone in to another account (or out). Drops the whole local copy, like a real account change.
    func switchAccount(to newUser: UserID?) {
        user = newUser
        cache = [:]
        queued = []
        continuation?.yield(.accountChanged(currentUser: newUser))
    }

    // MARK: Account

    func accountStatus() async -> BackendAccountStatus {
        if isOffline { return .unavailable }
        return user.map { .available($0) } ?? .noAccount
    }

    func currentUser() async throws -> UserID {
        guard let user else { throw BackendError.notSignedIn }
        return user
    }

    // MARK: Zones and records

    func ensureZone(_ name: String) async throws -> ZoneRef {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        let zone = ZoneRef(name: name, owner: me)
        cloud.createZone(zone)
        if cache[zone] == nil { cache[zone] = [:] }
        return zone
    }

    func deleteZone(_ zone: ZoneRef) async throws {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        guard zone.owner == me else { throw BackendError.notOwner(zone) }
        cloud.removeZone(zone)
        cache[zone] = nil
    }

    func save(_ drafts: [RecordDraft]) async throws {
        let me = try await currentUser()
        for d in drafts {
            if isOffline {
                queued.append(.save(d))
                cache[d.zone, default: [:]][d.name] = localRecord(d, me: me)
                continue
            }
            let previous = cache[d.zone]?[d.name]
            do {
                try cloud.write(d, by: me)
            } catch {
                // The write did not land. Do not leave an optimistic copy in the readable cache, or the next
                // publishMine would think it was sent (review point 3). A new backend after relaunch re-sends.
                cache[d.zone]?[d.name] = previous
                throw error
            }
            cache[d.zone, default: [:]][d.name] = cloud.zones[d.zone]?.records[d.name]
        }
    }

    func delete(_ names: [String], in zone: ZoneRef) async throws {
        let me = try await currentUser()
        for n in names {
            if isOffline { queued.append(.delete(n, zone)); cache[zone]?[n] = nil; continue }
            try cloud.erase(n, in: zone, by: me)
            cache[zone]?[n] = nil
        }
    }

    private func localRecord(_ d: RecordDraft, me: UserID) -> BackendRecord {
        BackendRecord(zone: d.zone, name: d.name, kind: d.kind, payload: d.payload,
                      creator: cache[d.zone]?[d.name]?.creator ?? me, lastModifiedBy: me, modifiedAt: cloud.now())
    }

    func sync() async throws {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        // 1. Send what was queued while offline. The server may refuse some of it.
        let work = queued
        queued = []
        for w in work {
            do {
                switch w {
                case .save(let d): try cloud.write(d, by: me)
                case .delete(let n, let z): try cloud.erase(n, in: z, by: me)
                }
            } catch let e as BackendError { failedQueuedWrites.append(e) }
        }
        // 2. Fetch: my copy becomes what the server lets me read.
        let readable = cloud.readableZones(for: me)
        var changed = Set<ZoneRef>()
        let gone = Set(cache.keys).subtracting(readable.keys)
        for (zone, z) in readable where cache[zone] != z.records {
            changed.insert(zone)
            cache[zone] = z.records
        }
        for zone in gone { cache[zone] = nil }
        if !gone.isEmpty { continuation?.yield(.zonesRemoved(gone)) }
        if !changed.isEmpty { continuation?.yield(.recordsChanged(changed)) }
    }

    // MARK: Reading

    func visibleZones() async -> [ZoneRef] { cache.keys.sorted { $0.description < $1.description } }

    func records(in zone: ZoneRef) async -> [BackendRecord] {
        (cache[zone]?.values).map { Array($0).sorted { $0.name < $1.name } } ?? []
    }

    // MARK: Sharing

    func createShare(zone: ZoneRef, publicPermission: SharePermission, title: String) async throws -> URL {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        return try cloud.share(zone, by: me, publicPermission: publicPermission)
    }

    func shareURL(for zone: ZoneRef) async -> URL? { cloud.zones[zone]?.share?.url }

    func setPublicPermission(_ permission: SharePermission, zone: ZoneRef) async throws {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        try cloud.editShare(zone, by: me) { $0.publicPermission = permission }
    }

    func participants(of zone: ZoneRef) async throws -> [ParticipantInfo] {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        return try cloud.participantList(zone, for: me)
    }

    @discardableResult
    func addParticipant(lookup: String, to zone: ZoneRef, permission: SharePermission) async throws -> UserID {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        guard zone.owner == me else { throw BackendError.notOwner(zone) }       // only the owner invites
        let key = lookup.trimmingCharacters(in: .whitespaces).lowercased()
        guard let other = cloud.directory[key], !cloud.unknownUsers.contains(other) else { throw BackendError.lookupFailed(key) }
        try cloud.editShare(zone, by: me) { s in
            if s.participants[other] == nil {
                s.participants[other] = ParticipantInfo(userID: other, permission: permission, accepted: false, invited: true,
                                                        displayName: lookup)
            } else { s.participants[other]!.invited = true }
        }
        return other
    }

    func addParticipant(_ other: UserID, to zone: ZoneRef, permission: SharePermission) async throws {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        if cloud.unknownUsers.contains(other) { throw BackendError.lookupFailed(other) }   // U15
        try cloud.editShare(zone, by: me) { s in
            // Adding someone twice keeps their acceptance (concurrent adds are safe, review point 22).
            // `invited` marks them as an explicit (private) participant that survives publicPermission = .none.
            if s.participants[other] == nil { s.participants[other] = ParticipantInfo(userID: other, permission: permission, accepted: false, invited: true) }
            else { s.participants[other]!.permission = permission; s.participants[other]!.invited = true }
        }
    }

    func removeParticipant(_ other: UserID, from zone: ZoneRef) async throws {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        try cloud.editShare(zone, by: me) { $0.participants[other] = nil }
        cloud.removedParticipants.append((zone, other))
    }

    func peekShare(_ url: URL) async throws -> ZoneRef {
        _ = try await currentUser()
        if isOffline { throw BackendError.offline }
        return try cloud.shareZone(url)
    }

    func ownedZones() async throws -> [ZoneRef] {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        return cloud.allZones().filter { $0.owner == me }
    }

    func acceptShare(_ url: URL) async throws -> ZoneRef {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        let zone = try cloud.accept(url, by: me)
        // The zone is now mine to read, but like the real shared database its records arrive on a later fetch.
        if cloud.delayAcceptedRecords { cache[zone] = cache[zone] ?? [:] } else { try await sync() }
        return zone
    }

    func leave(zone: ZoneRef) async throws {
        let me = try await currentUser()
        if isOffline { throw BackendError.offline }
        cloud.leaveShare(zone, user: me)
        cache[zone] = nil
    }
}

extension InMemoryCloud {
    fileprivate func readableZones(for user: UserID) -> [ZoneRef: ServerZone] { readable(by: user) }
}
