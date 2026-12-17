import CloudKit
import Foundation

/// Plan B P2 (docs/PUBLIC_DB_PLAN.md V2.2, V2.3): the CloudKit public database, as small as the sync needs.
/// One record type, `SSBox` { tag: String (QUERYABLE), box: Bytes }, plus the system creator (QUERYABLE).
/// The server sets `creator`; only the creator may change or delete a record (public DB default role).
struct PublicBox: Equatable {
    var recordName: String
    var tag: String
    var box: Data
    /// Who wrote it, as the server says. Never `__defaultOwner__`: stores map that to the signed-in user.
    var creator: UserID
    var modifiedAt: Date
    /// P9: the sealed full photo, only when asked for (`fetch(..., withPhoto: true)`); queries never carry it.
    var photoData: Data? = nil
}

protocol PublicStore: AnyObject {
    /// The signed-in iCloud user (throws `.notSignedIn` without one). Reads work without it.
    func currentUser() async throws -> UserID
    /// Creates or replaces one of MY records. Someone else's record name throws `.permissionDenied`.
    @discardableResult
    func save(recordName: String, tag: String, box: Data) async throws -> PublicBox
    /// P9: a photo record (`box` + `photoData`). Same rules as `save`.
    @discardableResult
    func savePhoto(recordName: String, tag: String, box: Data, photoData: Data) async throws -> PublicBox
    /// P9: records by name (no query, no index). Missing names are left out. `withPhoto` adds `photoData`.
    func fetch(recordNames: [String], withPhoto: Bool) async throws -> [PublicBox]
    /// Records with this tag (and creator, when given). Without a creator at most `PublicStoreLimits.openPages` pages are
    /// read, so a flood of junk under a copied tag has a bounded cost (review finding 4). May lag behind recent writes.
    func query(tag: String, creator: UserID?) async throws -> [PublicBox]
    /// Records with this tag, page by page, up to `maxPages` pages (the fallback when the creator is unknown).
    func scan(tag: String, maxPages: Int) async throws -> [PublicBox]
    /// Names, creators and times only (`box` left empty), page by page: what an open listing a stranger could flood
    /// may download (code review #4). Fetch the few boxes worth reading by name afterwards.
    func names(tag: String, maxPages: Int) async throws -> [PublicBox]
    /// Deletes one of my records. Gone already = success.
    func delete(recordName: String) async throws
    /// Every record I created, all tags (for "Delete all my shared data", App Store 5.1.1(v)).
    func queryMine() async throws -> [PublicBox]
    /// A push when a record with this tag changes. Without `alert` it is silent (any change; the app syncs). With `alert` it is
    /// visible, fires on record creation only and carries a fixed text. Saving twice is fine.
    func subscribe(tag: String, alert: PushAlert?) async throws
    func unsubscribe(tag: String, alert: PushAlert?) async throws
}

extension PublicStore {
    func subscribe(tag: String) async throws { try await subscribe(tag: tag, alert: nil) }
    func unsubscribe(tag: String) async throws { try await unsubscribe(tag: tag, alert: nil) }
}

/// The three visible pushes (docs/NOTIFY_JOIN_PLAN.md). The text is the English sentence, which is also its key in
/// `Localizable.xcstrings`: the system shows the device language's version. Nothing from the (sealed) record goes in a push.
enum PushAlert: String, CaseIterable {
    case joinRequest, accepted, declined

    var key: String {
        switch self {
        case .joinRequest: "Someone wants to join your shared streak. Open Fun Streak to answer."
        case .accepted: "Your request to join was accepted."
        case .declined: "Your request to join was declined."
        }
    }
    var idPrefix: String {
        switch self {
        case .joinRequest: "sj-"
        case .accepted: "sy-"
        case .declined: "sn-"
        }
    }
    static let idPrefixes = Set(allCases.map(\.idPrefix))
}

enum PublicStoreLimits {
    static let pageSize = 100
    static let openPages = 2
    static func subscriptionID(_ tag: String, alert: PushAlert? = nil) -> String { (alert?.idPrefix ?? "ss-") + tag }
}

// MARK: - In-memory fake

/// The fake public database, shared by every pretend phone. As harsh as the review says the real one is:
/// creator-only writes, server-set creator, queries that lag behind writes, anyone may write junk under any tag.
final class InMemoryPublicDB {
    struct Stored {
        var box: PublicBox
        /// Queries by other users skip this record until this many of their queries have run.
        var hiddenForQueries: Int
    }

    private(set) var records: [String: Stored] = [:]
    private(set) var subscriptions: [UserID: Set<String>] = [:]
    /// Visible alerts, as "<kind>:<tag>".
    private(set) var alertSubscriptions: [UserID: Set<String>] = [:]
    var now: () -> Date
    /// A fresh record is missing from this many queries by others (eventual consistency, review finding 6).
    var queryLag = 0
    /// The next call fails once with this error (rate limit, network).
    var failNext: BackendError?
    /// Every query takes this long and, like CloudKit, stops with an error when its task is cancelled.
    var queryDelay: Duration?
    /// Saving a subscription fails with this (Production answered CKError 12 for the join-request one).
    var failSubscribe: BackendError?
    /// `failNext` waits until this many calls have passed (to fail a step in the middle of a sequence).
    var failAfterCalls = 0
    private let lock = NSRecursiveLock()

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    func store(for user: UserID?) -> InMemoryPublicStore { InMemoryPublicStore(db: self, user: user) }

    fileprivate func locked<T>(_ body: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try body() }

    /// Every store call (for the sync-cost tests).
    private(set) var calls = 0
    func resetCalls() { calls = 0 }

    fileprivate func takeFailure() throws {
        calls += 1
        guard let e = failNext else { return }
        if failAfterCalls > 0 { failAfterCalls -= 1; return }
        failNext = nil
        throw e
    }

    fileprivate func put(_ b: PublicBox, by user: UserID) throws -> PublicBox {
        try locked {
            if let old = records[b.recordName], old.box.creator != user { throw BackendError.permissionDenied(ZoneRef(name: b.tag, owner: old.box.creator)) }
            var stored = b
            stored.creator = user
            stored.modifiedAt = now()
            records[b.recordName] = Stored(box: stored, hiddenForQueries: queryLag)
            return stored
        }
    }

    fileprivate func remove(_ name: String, by user: UserID) throws {
        try locked {
            guard let old = records[name] else { return }
            guard old.box.creator == user else { throw BackendError.permissionDenied(ZoneRef(name: old.box.tag, owner: old.box.creator)) }
            records[name] = nil
        }
    }

    fileprivate func find(tag: String?, creator: UserID?, reader: UserID?, limit: Int?) -> [PublicBox] {
        locked {
            var out: [PublicBox] = []
            for name in records.keys.sorted() {
                guard var s = records[name] else { continue }
                guard tag == nil || s.box.tag == tag, creator == nil || s.box.creator == creator else { continue }
                if s.box.creator != reader && s.hiddenForQueries > 0 {
                    s.hiddenForQueries -= 1
                    records[name] = s
                    continue
                }
                var b = s.box
                b.photoData = nil                                       // queries leave the photo out (desiredKeys)
                out.append(b)
                if let limit, out.count >= limit { break }
            }
            return out
        }
    }

    fileprivate func byName(_ names: [String]) -> [PublicBox] { locked { names.compactMap { records[$0]?.box } } }

    fileprivate func setSubscription(_ tag: String, alert: PushAlert?, on: Bool, for user: UserID) {
        locked {
            if let alert {
                let key = "\(alert.rawValue):\(tag)"
                if on { alertSubscriptions[user, default: []].insert(key) } else { alertSubscriptions[user]?.remove(key) }
            } else if on { subscriptions[user, default: []].insert(tag) } else { subscriptions[user]?.remove(tag) }
        }
    }

    /// For tests: a stranger floods a tag. The names sort first, so a capped open query sees only junk.
    func flood(tag: String, count: Int, by user: UserID) {
        for i in 0..<count { _ = try? put(PublicBox(recordName: "!junk-\(user)-\(String(format: "%05d", i))", tag: tag, box: Data(count: 64), creator: user, modifiedAt: now()), by: user) }
    }
}

final class InMemoryPublicStore: PublicStore {
    let db: InMemoryPublicDB
    var user: UserID?

    init(db: InMemoryPublicDB, user: UserID?) { self.db = db; self.user = user }

    func currentUser() async throws -> UserID {
        guard let user else { throw BackendError.notSignedIn }
        return user
    }

    @discardableResult
    func save(recordName: String, tag: String, box: Data) async throws -> PublicBox {
        let me = try await currentUser()
        try db.takeFailure()
        return try db.put(PublicBox(recordName: recordName, tag: tag, box: box, creator: me, modifiedAt: db.now()), by: me)
    }

    @discardableResult
    func savePhoto(recordName: String, tag: String, box: Data, photoData: Data) async throws -> PublicBox {
        let me = try await currentUser()
        try db.takeFailure()
        return try db.put(PublicBox(recordName: recordName, tag: tag, box: box, creator: me, modifiedAt: db.now(), photoData: photoData), by: me)
    }

    func fetch(recordNames: [String], withPhoto: Bool) async throws -> [PublicBox] {
        try db.takeFailure()
        return db.byName(recordNames).map { b in var b = b; if !withPhoto { b.photoData = nil }; return b }
    }

    func query(tag: String, creator: UserID?) async throws -> [PublicBox] {
        if let d = db.queryDelay { try await Task.sleep(for: d) }
        try db.takeFailure()
        return db.find(tag: tag, creator: creator, reader: user,
                       limit: creator == nil ? PublicStoreLimits.pageSize * PublicStoreLimits.openPages : nil)
    }

    func scan(tag: String, maxPages: Int) async throws -> [PublicBox] {
        try db.takeFailure()
        return db.find(tag: tag, creator: nil, reader: user, limit: PublicStoreLimits.pageSize * maxPages)
    }

    func names(tag: String, maxPages: Int) async throws -> [PublicBox] {
        try db.takeFailure()
        return db.find(tag: tag, creator: nil, reader: user, limit: PublicStoreLimits.pageSize * maxPages).map { b in
            var b = b; b.box = Data(); return b
        }
    }

    func delete(recordName: String) async throws {
        let me = try await currentUser()
        try db.takeFailure()
        try db.remove(recordName, by: me)
    }

    func queryMine() async throws -> [PublicBox] {
        let me = try await currentUser()
        try db.takeFailure()
        return db.find(tag: nil, creator: me, reader: me, limit: nil)
    }

    func subscribe(tag: String, alert: PushAlert?) async throws {
        if let e = db.failSubscribe, alert != nil { throw e }
        db.setSubscription(tag, alert: alert, on: true, for: try await currentUser())
    }
    func unsubscribe(tag: String, alert: PushAlert?) async throws { db.setSubscription(tag, alert: alert, on: false, for: try await currentUser()) }
}

// MARK: - CloudKit

/// The real public database. UNVERIFIED(U-P1, U-P2, U-P10..U-P13): run the P0 probe first.
final class CloudKitPublicStore: PublicStore, @unchecked Sendable {
    static let recordType = "SSBox"
    /// P9: Bytes, added in Development before the first `SSBox` deploy (docs/PUBLIC_DB_PLAN.md 14.0 #5, #15).
    static let photoField = "photoData"
    /// Every query and the thumbnail fetch leave the photo out.
    static let smallKeys: [CKRecord.FieldKey] = ["tag", "box"]
    private let container: CKContainer
    private var db: CKDatabase { container.publicCloudDatabase }
    private let lock = NSLock()
    private var me: UserID?

    init(containerID: String = CloudKitBackend.containerID) {
        container = CKContainer(identifier: containerID)
        // A different iCloud account: forget the cached user id so the next call asks again.
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
            self?.lock.withLock { self?.me = nil }
        }
    }

    /// Runs a CloudKit call in its own unstructured task. A screen that goes away, a pull-to-refresh that is restarted or a
    /// debounce that is cancelled must not cancel a call on the wire: that came back as "CKError 20, Operation Cancelled"
    /// on every refresh (build 121, from the person's debug report).
    /// One call, in its own task. A busy or rate-limited server is asked again up to twice, after the time it names (at most
    /// 10 s, else 2 s then 4 s, +-30% jitter). The pause is shared: while one call waits out a rate limit, every other call
    /// waits too. A call that CloudKit itself cancels (code 20) is logged with its context and tried once more.
    static func shielded<T>(_ what: String = "call", _ body: @escaping () async throws -> T) async throws -> T {
        try await Task {
            var attempt = 0, cancelledOnce = false
            while true {
                await RateLimitPause.wait()
                let started = Date()
                do { return try await body() }
                catch let e as CKError where e.code == .operationCancelled && !cancelledOnce {
                    cancelledOnce = true
                    DebugErrorLog.record(BackendError.other("CKError 20 in \(what) after \(Int(Date().timeIntervalSince(started) * 1000)) ms, retrying once"))
                }
                catch let e as CKError where attempt < 2 && retryable(e.code) {
                    attempt += 1
                    let delay = min(10, e.retryAfterSeconds ?? Double(2 * attempt)) * Double.random(in: 0.7...1.3)
                    if e.code == .requestRateLimited { RateLimitPause.set(for: delay) }
                    try await Task.sleep(for: .seconds(delay))
                }
            }
        }.value
    }
    static func retryable(_ code: CKError.Code) -> Bool { [.requestRateLimited, .serviceUnavailable, .zoneBusy].contains(code) }

    func currentUser() async throws -> UserID {
        if let known = lock.withLock({ me }) { return known }
        do {
            let id = try await container.userRecordID().recordName
            lock.withLock { me = id }
            return id
        } catch { throw CKErrorMapper.map(error) }
    }

    /// The writer's own device may report its creator as `__defaultOwner__` (review finding 7).
    static func creator(_ name: String?, me: UserID?) -> UserID {
        guard let name else { return "" }
        if name == CKCurrentUserDefaultName || name == "__defaultOwner__" { return me ?? name }
        return name
    }

    private func box(_ r: CKRecord) -> PublicBox? {
        guard r.recordType == Self.recordType, let tag = r["tag"] as? String else { return nil }
        let box = r["box"] as? Data ?? Data()                    // empty in a names-only listing
        return PublicBox(recordName: r.recordID.recordName, tag: tag, box: box,
                         creator: Self.creator(r.creatorUserRecordID?.recordName, me: lock.withLock { me }),
                         modifiedAt: r.modificationDate ?? Date(), photoData: r[Self.photoField] as? Data)
    }

    @discardableResult
    func save(recordName: String, tag: String, box: Data) async throws -> PublicBox {
        let me = try await currentUser()
        let r = CKRecord(recordType: Self.recordType, recordID: CKRecord.ID(recordName: recordName))
        r["tag"] = tag as NSString
        r["box"] = box as NSData
        do {
            // `.allKeys` replaces my existing record without fetching its change tag first (UNVERIFIED U-P8).
            let db = self.db
            let (saved, _) = try await Self.shielded("save") { try await db.modifyRecords(saving: [r], deleting: [], savePolicy: .allKeys) }
            guard let result = saved[r.recordID] else { throw BackendError.other("no save result") }
            let rec = try result.get()
            return self.box(rec) ?? PublicBox(recordName: recordName, tag: tag, box: box, creator: me, modifiedAt: Date())
        } catch { throw CKErrorMapper.map(error) }
    }

    @discardableResult
    func savePhoto(recordName: String, tag: String, box: Data, photoData: Data) async throws -> PublicBox {
        let me = try await currentUser()
        let r = CKRecord(recordType: Self.recordType, recordID: CKRecord.ID(recordName: recordName))
        r["tag"] = tag as NSString
        r["box"] = box as NSData
        r[Self.photoField] = photoData as NSData
        do {
            let db = self.db
            let (saved, _) = try await Self.shielded("save") { try await db.modifyRecords(saving: [r], deleting: [], savePolicy: .allKeys) }
            guard let result = saved[r.recordID] else { throw BackendError.other("no save result") }
            let rec = try result.get()
            return self.box(rec) ?? PublicBox(recordName: recordName, tag: tag, box: box, creator: me, modifiedAt: Date())
        } catch { throw CKErrorMapper.map(error) }
    }

    func fetch(recordNames: [String], withPhoto: Bool) async throws -> [PublicBox] {
        guard !recordNames.isEmpty else { return [] }
        do {
            let db = self.db
            let ids = recordNames.map { CKRecord.ID(recordName: $0) }
            let keys = withPhoto ? nil : Self.smallKeys
            let results = try await Self.shielded("fetch") { try await db.records(for: ids, desiredKeys: keys) }
            // A missing name is normal (deleted, expired). A record that cannot be read right now is skipped, not fatal:
            // one bad item must not fail the whole refresh. Only when every item failed does the call throw.
            var firstError: Error?
            let records = results.values.compactMap { r -> CKRecord? in
                do { return try r.get() }
                catch let e as CKError where e.code == .unknownItem { return nil }
                catch { firstError = firstError ?? error; return nil }
            }
            if records.isEmpty, let firstError { throw firstError }
            return records.compactMap(box)
        } catch { throw CKErrorMapper.map(error) }
    }

    /// A query. A failed record fails the whole call (code review #5): a partial result must never look like
    /// "the owner's hub is missing".
    private func run(_ predicate: NSPredicate, maxPages: Int?, keys: [CKRecord.FieldKey] = CloudKitPublicStore.smallKeys) async throws -> [PublicBox] {
        let q = CKQuery(recordType: Self.recordType, predicate: predicate)
        var out: [PublicBox] = []
        var pages = 0
        do {
            let db = self.db
            var (results, cursor) = try await Self.shielded("query") { try await db.records(matching: q, desiredKeys: keys, resultsLimit: PublicStoreLimits.pageSize) }
            while true {
                out += try results.map { try $0.1.get() }.compactMap(box)
                pages += 1
                guard let next = cursor, maxPages.map({ pages < $0 }) ?? true else { break }
                (results, cursor) = try await Self.shielded("query page") { try await db.records(continuingMatchFrom: next, desiredKeys: keys,
                                                                                     resultsLimit: PublicStoreLimits.pageSize) }
            }
        } catch { throw CKErrorMapper.map(error) }
        return out
    }

    func query(tag: String, creator: UserID?) async throws -> [PublicBox] {
        if let creator {
            let ref = CKRecord.Reference(recordID: CKRecord.ID(recordName: creator), action: .none)
            return try await run(NSPredicate(format: "tag == %@ AND creatorUserRecordID == %@", tag, ref), maxPages: nil)
        }
        return try await run(NSPredicate(format: "tag == %@", tag), maxPages: PublicStoreLimits.openPages)
    }

    func scan(tag: String, maxPages: Int) async throws -> [PublicBox] {
        try await run(NSPredicate(format: "tag == %@", tag), maxPages: maxPages)
    }

    func names(tag: String, maxPages: Int) async throws -> [PublicBox] {
        try await run(NSPredicate(format: "tag == %@", tag), maxPages: maxPages, keys: ["tag"])
    }

    func delete(recordName: String) async throws {
        _ = try await currentUser()
        let db = self.db
        do { _ = try await Self.shielded("delete") { try await db.deleteRecord(withID: CKRecord.ID(recordName: recordName)) } }
        catch let e as CKError where e.code == .unknownItem { return }
        catch { throw CKErrorMapper.map(error) }
    }

    func queryMine() async throws -> [PublicBox] {
        let me = try await currentUser()
        let ref = CKRecord.Reference(recordID: CKRecord.ID(recordName: me), action: .none)
        return try await run(NSPredicate(format: "creatorUserRecordID == %@", ref), maxPages: nil)
    }

    func subscribe(tag: String, alert: PushAlert?) async throws {
        let s = CKQuerySubscription(recordType: Self.recordType, predicate: NSPredicate(format: "tag == %@", tag),
                                    subscriptionID: PublicStoreLimits.subscriptionID(tag, alert: alert),
                                    options: alert == nil ? [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion]
                                                          : [.firesOnRecordCreation])
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        if let alert {
            // A visible push with a fixed text: no alertBody, no desiredKeys, nothing from the record.
            info.alertLocalizationKey = alert.key
            info.soundName = "default"
            // No `collapseIDKey`: it names a FIELD of the record, and "joinRequest" is not one. Production answered the whole
            // subscription with CKError 12 (invalidArguments), so no join push ever arrived (build 121 debug report).
        }
        s.notificationInfo = info
        let db = self.db
        do { _ = try await Self.shielded("subscribe") { try await db.save(s) } }
        catch let e as CKError where e.code == .serverRejectedRequest || e.code == .constraintViolation { return }   // already there
        catch let e as CKError {
            // Say which subscription and what the server said (no tag, no record data): the code alone was not enough.
            let server = (e.userInfo["ServerErrorDescription"] as? String) ?? e.localizedDescription
            let kind = alert?.rawValue ?? "tag"
            throw BackendError.other("CKError \(e.code.rawValue) subscribe(\(kind)): \(String(server.replacingOccurrences(of: tag, with: "<tag>").prefix(160)))")
        }
        catch { throw CKErrorMapper.map(error) }
    }

    func unsubscribe(tag: String, alert: PushAlert?) async throws {
        let db = self.db
        do { _ = try await Self.shielded("unsubscribe") { try await db.deleteSubscription(withID: PublicStoreLimits.subscriptionID(tag, alert: alert)) } }
        catch let e as CKError where e.code == .unknownItem { return }
        catch { throw CKErrorMapper.map(error) }
    }
}

/// One pause for every CloudKit call: after a rate limit nothing is sent until the time the server named has passed.
enum RateLimitPause {
    private static let lock = NSLock()
    private static var until = Date.distantPast
    static func set(for seconds: TimeInterval) {
        lock.lock(); until = max(until, Date().addingTimeInterval(seconds)); lock.unlock()
    }
    static func wait() async {
        lock.lock(); let left = until.timeIntervalSinceNow; lock.unlock()
        if left > 0 { try? await Task.sleep(for: .seconds(min(left, 12))) }
    }
    static func reset() { lock.lock(); until = .distantPast; lock.unlock() }
}
