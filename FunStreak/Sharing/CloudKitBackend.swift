import CloudKit
import Foundation

/// The real iCloud implementation of `SharingBackend`. The ONLY file that talks to CloudKit for sharing.
/// Nothing here has run against a real account. Every behaviour we depend on is marked `UNVERIFIED(Mxx)` where it is used
/// and listed in docs/UNVERIFIED.md next to the M0 spike step that checks it. If a guess is wrong, the fix is in this file.
///
/// Apple documentation read for this file (all opened and read):
/// - CKSyncEngine: https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5
///   (one engine per database; we must persist its state; it does not resolve `serverRecordChanged` for us)
/// - CKShare (one share per zone, zone-wide share record name `CKRecordNameZoneWideShare`):
///   https://developer.apple.com/documentation/cloudkit/ckshare
/// - CKShare(recordZoneID:): https://developer.apple.com/documentation/cloudkit/ckshare/init(recordzoneid:)
/// - CKFetchShareParticipantsOperation (a private share can be accepted only after the owner adds the person):
///   https://developer.apple.com/documentation/cloudkit/ckfetchshareparticipantsoperation
/// - CKAcceptSharesOperation: https://developer.apple.com/documentation/cloudkit/ckacceptsharesoperation
/// - CKDatabaseSubscription (coalesced silent pushes; CKSyncEngine creates the subscription itself):
///   https://developer.apple.com/documentation/cloudkit/ckdatabasesubscription
/// - CKError.serverRecordChanged: https://developer.apple.com/documentation/cloudkit/ckerror/code/serverrecordchanged
///
/// Schema: ONE record type, `FSRecord`, with `kind` (String) and `payload` (Bytes). No index is needed because we never query.
/// In Production the type must be deployed first (docs/TESTFLIGHT.md step 8 and 9).
final class CloudKitBackend: NSObject, SharingBackend, CKSyncEngineDelegate, @unchecked Sendable {
    static let containerID = "iCloud.com.christinezhou.funstreak"
    static let recordType = "FSRecord"
    /// UNVERIFIED(M0-4b): fields set through `encryptedValues` may not be readable in a shared zone, so payloads are plain Bytes.
    static let encryptPayload = false

    private let container: CKContainer
    private let defaults: UserDefaults
    private let lock = NSRecursiveLock()

    // Guarded by `lock`.
    private var me: UserID?
    private var zones = Set<ZoneRef>()
    private var cache: [ZoneRef: [String: BackendRecord]] = [:]
    private var pendingRecords: [CKRecord.ID: CKRecord] = [:]
    private var systemFields: [CKRecord.ID: Data] = [:]
    private var failures: [CKRecord.ID: BackendError] = [:]
    private var continuation: AsyncStream<SyncUpdate>.Continuation?
    let updates: AsyncStream<SyncUpdate>

    private var privateEngine: CKSyncEngine?
    private var sharedEngine: CKSyncEngine?
    private var cacheDirty = false
    private var cacheWriteItem: DispatchWorkItem?

    init(containerID: String = CloudKitBackend.containerID, defaults: UserDefaults = .standard) {
        self.container = CKContainer(identifier: containerID)
        self.defaults = defaults
        var c: AsyncStream<SyncUpdate>.Continuation!
        updates = AsyncStream { c = $0 }
        super.init()
        continuation = c
        loadCache()
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    // MARK: Account

    func accountStatus() async -> BackendAccountStatus {
        do {
            switch try await container.accountStatus() {
            case .available: return .available(try await currentUser())
            case .noAccount: return .noAccount
            case .restricted: return .restricted
            default: return .unavailable
            }
        } catch { return .unavailable }
    }

    /// Verified against CloudKit once per launch, so an account switch while the app was closed is noticed before any
    /// write runs as the old user (review point 16).
    private var verifiedUser = false

    func currentUser() async throws -> UserID {
        if verifiedUser, let known = locked({ me }) {
            try await startEngines()
            return known
        }
        let id: String
        do { id = try await container.userRecordID().recordName } catch { throw CKErrorMapper.map(error) }
        let previous = locked { me }
        locked { me = id; verifiedUser = true }
        if let previous, previous != id {
            // The account changed while we were away; the engine's accountChange event handles the purge.
            continuation?.yield(.accountChanged(currentUser: id))
        }
        try await startEngines()
        return id
    }

    // MARK: Engines (CKSyncEngine, one per database)

    private func startEngines() async throws {
        guard locked({ privateEngine == nil }) else { return }
        func engine(_ db: CKDatabase, key: String) -> CKSyncEngine {
            var config = CKSyncEngine.Configuration(database: db, stateSerialization: loadState(key), delegate: self)
            config.automaticallySync = true
            return CKSyncEngine(config)
        }
        let p = engine(container.privateCloudDatabase, key: "private")
        let s = engine(container.sharedCloudDatabase, key: "shared")
        locked { privateEngine = p; sharedEngine = s }
    }

    private func engine(for zone: ZoneRef) -> CKSyncEngine? { zone.owner == locked({ me }) ? privateEngine : sharedEngine }

    private func loadState(_ key: String) -> CKSyncEngine.State.Serialization? {
        defaults.data(forKey: "fs.sync.state.\(key)").flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
    }

    // MARK: Zones and records

    private func ckZone(_ z: ZoneRef) -> CKRecordZone.ID {
        // My own zones use the "current user" owner name in CloudKit.
        CKRecordZone.ID(zoneName: z.name, ownerName: z.owner == locked({ me }) ? CKCurrentUserDefaultName : z.owner)
    }

    private func zoneRef(_ id: CKRecordZone.ID) -> ZoneRef {
        ZoneRef(name: id.zoneName, owner: id.ownerName == CKCurrentUserDefaultName ? (locked({ me }) ?? id.ownerName) : id.ownerName)
    }

    /// `modifyRecords`/`modifyRecordZones` do not throw for a single item that failed; they return per-item results
    /// (review point 5). Throw the first failure, mapped to our error.
    private func check<K>(_ results: [K: Result<some Any, Error>], zone: ZoneRef? = nil) throws {
        for r in results.values { if case .failure(let e) = r { throw CKErrorMapper.map(e, zone: zone) } }
    }

    func ensureZone(_ name: String) async throws -> ZoneRef {
        let me = try await currentUser()
        let ref = ZoneRef(name: name, owner: me)
        do {
            let (saved, deleted) = try await container.privateCloudDatabase.modifyRecordZones(saving: [CKRecordZone(zoneID: ckZone(ref))], deleting: [])
            try check(saved, zone: ref); try check(deleted, zone: ref)
        } catch { throw CKErrorMapper.map(error, zone: ref) }
        locked { zones.insert(ref); if cache[ref] == nil { cache[ref] = [:] }; saveCache() }
        return ref
    }

    func deleteZone(_ zone: ZoneRef) async throws {
        _ = try await currentUser()
        do {
            let (saved, deleted) = try await container.privateCloudDatabase.modifyRecordZones(saving: [], deleting: [ckZone(zone)])
            try check(saved, zone: zone); try check(deleted, zone: zone)
        } catch CKError.zoneNotFound { /* already gone */ } catch { throw CKErrorMapper.map(error, zone: zone) }
        // Clear every bit of engine and cache state for this zone, so a same-named zone later is not poisoned by old
        // record tags (review points 14, 28).
        locked {
            zones.remove(zone); cache[zone] = nil
            let prefix = ckZone(zone)
            let dead = systemFields.keys.filter { $0.zoneID == prefix }
            for id in dead { systemFields[id] = nil; pendingRecords[id] = nil; failures[id] = nil }
            engine(for: zone)?.state.add(pendingDatabaseChanges: [.deleteZone(prefix)])
            saveCache()
        }
    }

    func save(_ drafts: [RecordDraft]) async throws {
        let me = try await currentUser()
        var byEngine: [ObjectIdentifier: (CKSyncEngine, [CKSyncEngine.PendingRecordZoneChange])] = [:]
        var ids: [CKRecord.ID] = []
        for d in drafts {
            let id = CKRecord.ID(recordName: d.name, zoneID: ckZone(d.zone))
            let record = locked { systemFields[id] }.flatMap(Self.decodeSystemFields) ?? CKRecord(recordType: Self.recordType, recordID: id)
            Self.fill(record, kind: d.kind, payload: d.payload)
            locked {
                pendingRecords[id] = record
                failures[id] = nil
                // My own reads see my write at once (the server fills the real creator later).
                cache[d.zone, default: [:]][d.name] = BackendRecord(zone: d.zone, name: d.name, kind: d.kind, payload: d.payload,
                                                                    creator: cache[d.zone]?[d.name]?.creator ?? me, lastModifiedBy: me, modifiedAt: Date())
            }
            guard let e = engine(for: d.zone) else { continue }
            byEngine[ObjectIdentifier(e), default: (e, [])].1.append(.saveRecord(id))
            ids.append(id)
        }
        for (e, changes) in byEngine.values { e.state.add(pendingRecordZoneChanges: changes) }
        // The engine retries transient failures itself, so a throw here is a real problem (offline, quota).
        // The pending changes stay in engine state, so they are sent again later (review point 3).
        for (e, _) in byEngine.values {
            do { try await e.sendChanges() } catch { throw CKErrorMapper.map(error) }
        }
        // A read-only participant's write, or a quota failure, comes back as a failed save (review points 5, 14).
        if let denied = ids.compactMap({ id in locked { failures[id] } }).first {
            locked { for id in ids { if failures[id] != nil { cache[zoneRef(id.zoneID)]?[id.recordName] = nil } } }
            throw denied
        }
    }

    func delete(_ names: [String], in zone: ZoneRef) async throws {
        _ = try await currentUser()
        let ids = names.map { CKRecord.ID(recordName: $0, zoneID: ckZone(zone)) }
        locked { for n in names { cache[zone]?[n] = nil } }
        guard let e = engine(for: zone) else { return }
        e.state.add(pendingRecordZoneChanges: ids.map { .deleteRecord($0) })
        try await e.sendChanges()
    }

    func sync() async throws {
        _ = try await currentUser()
        for e in [privateEngine, sharedEngine].compactMap({ $0 }) {
            try await e.sendChanges()
            try await e.fetchChanges()
        }
    }

    // MARK: Reading

    func visibleZones() async -> [ZoneRef] { locked { zones.sorted { $0.description < $1.description } } }

    func records(in zone: ZoneRef) async -> [BackendRecord] {
        locked { (cache[zone]?.values).map { Array($0).sorted { $0.name < $1.name } } ?? [] }
    }

    // MARK: Sharing

    private func shareID(_ zone: ZoneRef) -> CKRecord.ID { CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: ckZone(zone)) }

    private func ckPermission(_ p: SharePermission) -> CKShare.ParticipantPermission {
        switch p { case .none: .none; case .readOnly: .readOnly; case .readWrite: .readWrite }
    }

    private func permission(_ p: CKShare.ParticipantPermission) -> SharePermission {
        switch p { case .readOnly: .readOnly; case .readWrite: .readWrite; default: .none }
    }

    private func fetchShare(_ zone: ZoneRef) async throws -> CKShare {
        let db = zone.owner == (try await currentUser()) ? container.privateCloudDatabase : container.sharedCloudDatabase
        guard let share = try await db.record(for: shareID(zone)) as? CKShare else { throw BackendError.notShared(zone) }
        return share
    }

    func createShare(zone: ZoneRef, publicPermission: SharePermission, title: String) async throws -> URL {
        _ = try await currentUser()
        let share = CKShare(recordZoneID: ckZone(zone))
        share[CKShare.SystemFieldKey.title] = title
        share.publicPermission = ckPermission(publicPermission)
        do {
            let (saved, deleted) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            try check(saved, zone: zone); try check(deleted, zone: zone)
        } catch {
            // The zone already has its share (an earlier try made it): use that one. `check` throws the mapped error,
            // so the old `catch let e as CKError` for this case never matched.
            let mapped = CKErrorMapper.map(error, zone: zone)
            if case .serverRecordChanged = mapped, let url = await shareURL(for: zone) { return url }
            if case .alreadyShared = mapped, let url = await shareURL(for: zone) { return url }
            throw mapped
        }
        // The share saved; reading its URL back is its own step in the error report.
        do {
            guard let url = try await fetchShare(zone).url else { throw BackendError.notShared(zone) }
            return url
        } catch { throw StepFailure(step: .fetchShareURL, error: CKErrorMapper.map(error, zone: zone), raw: CKErrorRecorder.last) }
    }

    func shareURL(for zone: ZoneRef) async -> URL? { try? await fetchShare(zone).url }

    func setPublicPermission(_ permission: SharePermission, zone: ZoneRef) async throws {
        let share = try await fetchShare(zone)
        share.publicPermission = ckPermission(permission)
        do {
            let (saved, deleted) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            try check(saved, zone: zone); try check(deleted, zone: zone)
        } catch { throw CKErrorMapper.map(error, zone: zone) }
    }

    func participants(of zone: ZoneRef) async throws -> [ParticipantInfo] {
        try await fetchShare(zone).participants.compactMap { p in
            guard p.role != .owner, let id = p.userIdentity.userRecordID?.recordName else { return nil }
            // UNVERIFIED(U33): a person the owner invited is a .privateUser; someone who used a public link is a .publicUser.
            let name = p.userIdentity.nameComponents.map { PersonNameComponentsFormatter().string(from: $0) }
                ?? p.userIdentity.lookupInfo?.emailAddress ?? p.userIdentity.lookupInfo?.phoneNumber
            return ParticipantInfo(userID: id, permission: permission(p.permission), accepted: p.acceptanceStatus == .accepted,
                                   invited: p.role == .privateUser, displayName: name)
        }
    }

    @discardableResult
    func addParticipant(lookup: String, to zone: ZoneRef, permission: SharePermission) async throws -> UserID {
        guard zone.owner == (try await currentUser()) else { throw BackendError.notOwner(zone) }
        let share = try await fetchShare(zone)
        let text = lookup.trimmingCharacters(in: .whitespaces)
        // UNVERIFIED(U31): an email or phone with no iCloud user fails the lookup (we show "isn't using iCloud").
        let participant: CKShare.Participant
        do {
            participant = text.contains("@") ? try await container.shareParticipant(forEmailAddress: text)
                                             : try await container.shareParticipant(forPhoneNumber: text)
        } catch {
            let mapped = CKErrorMapper.map(error)
            throw mapped.isTransient ? mapped : BackendError.lookupFailed(text)
        }
        participant.permission = ckPermission(permission)
        share.addParticipant(participant)
        do {
            let (saved, deleted) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            try check(saved, zone: zone); try check(deleted, zone: zone)
        } catch { throw CKErrorMapper.map(error, zone: zone) }
        return participant.userIdentity.userRecordID?.recordName ?? text
    }

    /// The hub's share and the container, for Apple's sharing sheet (UICloudSharingController) in the group screen.
    func sharingContext(for zone: ZoneRef) async throws -> (CKShare, CKContainer) {
        (try await fetchShare(zone), container)
    }

    func addParticipant(_ user: UserID, to zone: ZoneRef, permission: SharePermission) async throws {
        let share = try await fetchShare(zone)
        if share.participants.contains(where: { $0.userIdentity.userRecordID?.recordName == user }) { return }
        // UNVERIFIED(M0-2): looking a person up by user record ID, then adding them, lets them accept a private share.
        let participant: CKShare.Participant
        do { participant = try await container.shareParticipant(forUserRecordID: CKRecord.ID(recordName: user)) }
        catch { throw CKErrorMapper.map(error).isTransient ? CKErrorMapper.map(error) : .lookupFailed(user) }   // U15
        participant.permission = ckPermission(permission)
        share.addParticipant(participant)
        do {
            let (saved, deleted) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            try check(saved, zone: zone); try check(deleted, zone: zone)
        } catch { throw CKErrorMapper.map(error, zone: zone) }
    }

    func removeParticipant(_ user: UserID, from zone: ZoneRef) async throws {
        let share = try await fetchShare(zone)
        guard let p = share.participants.first(where: { $0.userIdentity.userRecordID?.recordName == user }) else { return }
        share.removeParticipant(p)
        do {
            let (saved, deleted) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            try check(saved, zone: zone); try check(deleted, zone: zone)
        } catch { throw CKErrorMapper.map(error, zone: zone) }
        // UNVERIFIED(M0-11, M0-12): how soon the removed person loses read access.
    }

    func peekShare(_ url: URL) async throws -> ZoneRef {
        _ = try await currentUser()
        do {
            let metadata = try await container.shareMetadata(for: url)
            return zoneRef(metadata.share.recordID.zoneID)   // UNVERIFIED(U25): metadata is readable before accept
        } catch { throw CKErrorMapper.map(error) }
    }

    func ownedZones() async throws -> [ZoneRef] {
        _ = try await currentUser()
        do {
            return try await container.privateCloudDatabase.allRecordZones()
                .map { zoneRef($0.zoneID) }
                .filter { $0.name != CKRecordZone.default().zoneID.zoneName }
        } catch { throw CKErrorMapper.map(error) }
    }

    func acceptShare(_ url: URL) async throws -> ZoneRef {
        _ = try await currentUser()
        let metadata = try await container.shareMetadata(for: url)
        // UNVERIFIED(M0-3): accepting without the person tapping the link (we hold the URL ourselves).
        _ = try await container.accept(metadata)
        let ref = zoneRef(metadata.share.recordID.zoneID)
        locked { zones.insert(ref); if cache[ref] == nil { cache[ref] = [:] }; saveCache() }
        try await sharedEngine?.fetchChanges()
        return ref
    }

    func leave(zone: ZoneRef) async throws {
        _ = try await currentUser()
        // UNVERIFIED(M0-15): deleting the share record from the shared database is how a participant leaves.
        // A share that is already gone maps to `.zoneNotFound`, so a retried leave (migration, review M5a #1) can finish.
        do { _ = try await container.sharedCloudDatabase.deleteRecord(withID: shareID(zone)) }
        catch { throw CKErrorMapper.map(error, zone: zone) }
        locked { zones.remove(zone); cache[zone] = nil; saveCache() }
    }

    // MARK: CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .stateUpdate(let update):
            let key = syncEngine.database.databaseScope == .shared ? "shared" : "private"
            defaults.set(try? JSONEncoder().encode(update.stateSerialization), forKey: "fs.sync.state.\(key)")

        case .accountChange(let change):
            // Drop the engine's own caches and state; the app decides which groups to keep by user id (review point 16).
            let newUser: UserID?
            switch change.changeType {
            case .signIn(let id): newUser = id.recordName
            case .switchAccounts(_, let id): newUser = id.recordName
            case .signOut: newUser = nil
            @unknown default: newUser = nil
            }
            locked { me = newUser; zones = []; cache = [:]; pendingRecords = [:]; systemFields = [:]; failures = [:]; privateEngine = nil; sharedEngine = nil; saveCache() }
            defaults.removeObject(forKey: "fs.sync.state.private")
            defaults.removeObject(forKey: "fs.sync.state.shared")
            // Build fresh engines for the new account, so old engine objects stop delivering into the new cache.
            if newUser != nil { try? await startEngines() }
            continuation?.yield(.accountChanged(currentUser: newUser))

        case .fetchedDatabaseChanges(let changes):
            var gone = Set<ZoneRef>()
            locked {
                for m in changes.modifications { zones.insert(zoneRef(m.zoneID)) }
                for d in changes.deletions {
                    // UNVERIFIED(M0-14): a deleted or un-shared zone arrives as a database deletion.
                    let ref = zoneRef(d.zoneID)
                    zones.remove(ref); cache[ref] = nil; gone.insert(ref)
                }
                saveCache()
            }
            if !gone.isEmpty { continuation?.yield(.zonesRemoved(gone)) }

        case .fetchedRecordZoneChanges(let changes):
            var touched = Set<ZoneRef>()
            locked {
                for m in changes.modifications {
                    let r = m.record
                    guard r.recordType == Self.recordType, let rec = Self.backendRecord(r, zone: zoneRef(r.recordID.zoneID),
                                                                                     me: me ?? "", mine: zoneRef(r.recordID.zoneID).owner == me) else { continue }
                    cache[rec.zone, default: [:]][rec.name] = rec
                    systemFields[r.recordID] = Self.encodeSystemFields(r)
                    zones.insert(rec.zone)
                    touched.insert(rec.zone)
                }
                for d in changes.deletions {
                    let z = zoneRef(d.recordID.zoneID)
                    cache[z]?[d.recordID.recordName] = nil
                    systemFields[d.recordID] = nil
                    touched.insert(z)
                }
                saveCache()
            }
            if !touched.isEmpty { continuation?.yield(.recordsChanged(touched)) }

        case .sentRecordZoneChanges(let sent):
            var retry: [CKSyncEngine.PendingRecordZoneChange] = []
            locked {
                for r in sent.savedRecords {
                    systemFields[r.recordID] = Self.encodeSystemFields(r)
                    pendingRecords[r.recordID] = nil
                }
                for f in sent.failedRecordSaves {
                    let id = f.record.recordID
                    switch f.error.code {
                    case .serverRecordChanged:
                        // We are the only writer of our own records, so our version wins: copy our fields onto the
                        // server's copy and send again (docs: serverRecordChanged).
                        if let server = f.error.serverRecord, let ours = pendingRecords[id] {
                            Self.fill(server, kind: ours["kind"] as? String ?? "", payload: PayloadField.data(from: ours["payload"]) ?? Data())
                            pendingRecords[id] = server
                            retry.append(.saveRecord(id))
                        }
                    case .unknownItem:
                        // The record is gone on the server (leave + rejoin reuses the zone name). Drop the stale tag
                        // and re-queue once as a fresh record (review point 14).
                        systemFields[id] = nil
                        if let ours = pendingRecords[id] {
                            let fresh = CKRecord(recordType: Self.recordType, recordID: id)
                            Self.fill(fresh, kind: ours["kind"] as? String ?? "", payload: PayloadField.data(from: ours["payload"]) ?? Data())
                            pendingRecords[id] = fresh
                            retry.append(.saveRecord(id))
                        }
                    case .permissionFailure, .zoneNotFound:
                        failures[id] = f.error.code == .permissionFailure ? .permissionDenied(zoneRef(id.zoneID)) : .zoneNotFound(zoneRef(id.zoneID))
                        pendingRecords[id] = nil
                    case .quotaExceeded:
                        CKErrorRecorder.record(f.error)
                        failures[id] = .quota
                        pendingRecords[id] = nil
                    case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy,
                         .notAuthenticated, .accountTemporarilyUnavailable, .batchRequestFailed, .operationCancelled,
                         .serverResponseLost:
                        break   // transient: the engine retries these itself
                    default:
                        // Anything else (a schema mismatch is `invalidArguments` / `serverRejectedRequest`) was
                        // ignored before, so a save looked fine while nothing reached iCloud. Now the save throws.
                        failures[id] = CKErrorMapper.map(f.error, zone: zoneRef(id.zoneID))
                        pendingRecords[id] = nil
                    }
                }
                saveCache()
            }
            if !retry.isEmpty { syncEngine.state.add(pendingRecordZoneChanges: retry) }

        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in self.locked { self.pendingRecords[id] } }
    }

    // MARK: Record conversion

    static func fill(_ record: CKRecord, kind: String, payload: Data) {
        record["kind"] = kind
        record["payload"] = PayloadField.value(payload)
    }

    /// Resolves a CloudKit user record name to a stable `UserID` (review point 12). `__defaultOwner__` means "the owner
    /// of the zone this record is in": that is me only in my own zones, otherwise the zone's owner. Mapping it to "me"
    /// everywhere was the bug: it made `lastModifiedBy == hub.owner` fail for every record the zone owner wrote.
    static func resolveUser(_ name: String?, zoneOwner: UserID, me: UserID) -> UserID {
        guard let name else { return "" }
        if name == CKCurrentUserDefaultName || name == "__defaultOwner__" { return zoneOwner }
        return name
    }

    private static func backendRecord(_ r: CKRecord, zone: ZoneRef, me: UserID, mine: Bool) -> BackendRecord? {
        guard let kind = r["kind"] as? String, let payload = PayloadField.data(from: r["payload"]) else { return nil }
        // UNVERIFIED(M0-7): `creatorUserRecordID` / `lastModifiedUserRecordID` name the real writer, even in shared zones.
        return BackendRecord(zone: zone, name: r.recordID.recordName, kind: kind, payload: payload,
                             creator: resolveUser(r.creatorUserRecordID?.recordName, zoneOwner: zone.owner, me: me),
                             lastModifiedBy: resolveUser(r.lastModifiedUserRecordID?.recordName, zoneOwner: zone.owner, me: me),
                             modifiedAt: r.modificationDate ?? Date())
    }

    private static func encodeSystemFields(_ r: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        r.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private static func decodeSystemFields(_ data: Data) -> CKRecord? {
        guard let coder = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        coder.requiresSecureCoding = true
        return CKRecord(coder: coder)
    }

    // MARK: Cache on disk (so a relaunch does not need a full fetch)

    private struct CacheFile: Codable {
        struct Rec: Codable { var zone: ZoneRef; var name: String; var kind: String; var payload: Data; var creator: String; var lastModifiedBy: String; var modifiedAt: Date }
        var me: String?
        var zones: [ZoneRef]
        var records: [Rec]
    }

    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("funstreak.cloudcache.json")
    }

    /// Debounced, off-main cache write (review point 25). `saveCache()` is called under the lock on whatever thread an
    /// engine event arrives on; it only marks the cache dirty and schedules one write 0.5 s later.
    private func saveCache() {
        cacheDirty = true
        cacheWriteItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flushCache() }
        cacheWriteItem = item
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    /// Deletes the cache file (review point 33): other people's data must not linger after the last shared group is gone.
    func clearCacheFile() {
        locked { cacheDirty = false; cacheWriteItem?.cancel() }
        try? FileManager.default.removeItem(at: cacheURL)
    }

    private func flushCache() {
        let file: CacheFile = locked {
            cacheDirty = false
            let recs = cache.values.flatMap { $0.values }.map {
                CacheFile.Rec(zone: $0.zone, name: $0.name, kind: $0.kind, payload: $0.payload, creator: $0.creator,
                              lastModifiedBy: $0.lastModifiedBy, modifiedAt: $0.modifiedAt)
            }
            return CacheFile(me: me, zones: Array(zones), records: recs)
        }
        guard let data = try? JSONEncoder().encode(file) else { return }
        // Protect other people's data: readable only after first unlock, and never in an iCloud/iTunes backup (point 33).
        try? data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = cacheURL
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL), let file = try? JSONDecoder().decode(CacheFile.self, from: data) else { return }
        me = file.me
        zones = Set(file.zones)
        for z in file.zones { cache[z] = [:] }
        for r in file.records {
            cache[r.zone, default: [:]][r.name] = BackendRecord(zone: r.zone, name: r.name, kind: r.kind, payload: r.payload,
                                                                creator: r.creator, lastModifiedBy: r.lastModifiedBy, modifiedAt: r.modifiedAt)
        }
    }
}

/// The `payload` field as deployed to Production: **Bytes (List)**, not plain Bytes (the schema was deployed that way and
/// a Production field can never change type). Writes are a one-element list; reads take the first element, and also
/// accept plain Bytes (records written to Development before the change). Anything else is not a valid record.
/// UNVERIFIED(U54): list-of-bytes round trip on real CloudKit.
enum PayloadField {
    static func value(_ data: Data) -> CKRecordValue { [data] as NSArray }

    static func data(from value: Any?) -> Data? {
        if let list = value as? [Data] { return list.first }      // extras are ignored
        if let single = value as? Data { return single }
        return nil
    }
}
