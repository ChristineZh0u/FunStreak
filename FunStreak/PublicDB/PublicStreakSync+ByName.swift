import Foundation

/// Fetch by derived record name (docs/FETCH_BY_NAME_PLAN.md). New builds write each person's member, likes and comments
/// records under names only a key holder can compute, so a reader asks for everyone's records in ONE call instead of one
/// query per person and kind. Old builds keep random names under the same tags; anything not found by name is read the old
/// way (tag + creator query), so a mixed streak works in both directions.
extension StreakKey {
    func memberName(_ user: UserID) -> String { "m-" + StreakKDF.tag(raw, info: "fs-member-name-v1|\(user)|g\(generation)") }
    func reactName(_ user: UserID) -> String { "r-" + StreakKDF.tag(raw, info: "fs-react-name-v1|\(user)|g\(generation)") }
    func commentName(_ user: UserID) -> String { "c-" + StreakKDF.tag(raw, info: "fs-cmt-name-v1|\(user)|g\(generation)") }
}

enum RecordKind: String { case member, react, comment }

/// In-memory only (rebuilt after a relaunch): which names to skip, when each fallback query last ran, the last batch fetch.
struct ByNameState {
    /// "streak|user|kind": a stranger holds the derived name, so this pair is read by query only.
    var squatted: Set<String> = []
    /// "streak|user|kind": my write to my own derived name was refused, so I keep my old random name.
    var derivedDenied: Set<String> = []
    /// "streak|user|kind": when the stale-check query last ran.
    var lastQuery: [String: Date] = [:]
    /// The last batch fetch of a streak, reused by the next reader for a few seconds.
    /// `used`: which readers already took it. Each reader (members, likes, comments) takes a batch once, so a second read of the
    /// same kind always fetches again and never shows old data.
    var batch: [UUID: (at: Date, boxes: [String: PublicBox], used: Set<RecordKind>)] = [:]
    /// Store calls made by readers, for the request-count tests and the debug report.
    var fetchCalls = 0, queryCalls = 0
}

extension PublicStreakSync {
    /// A derived record older than this is double-checked with a query (an old build of the same person may have written a
    /// newer one under a random name). At most once per `staleQueryEvery` per person and kind.
    static let staleAfter: TimeInterval = 36 * 3600
    static let staleQueryEvery: TimeInterval = 6 * 3600
    static let batchReuse: TimeInterval = 15
    /// A person with NO derived likes or comments record is either someone who never liked or commented, or an older build.
    /// Asking by tag every sync would cost what the old way cost, so it is asked at most this often (member records are
    /// always asked: a missing one means an older build or a person who has not moved yet).
    static let missingQueryEvery: TimeInterval = 10 * 60

    private func pairKey(_ id: UUID, _ user: UserID, _ kind: RecordKind) -> String { "\(id.uuidString)|\(user)|\(kind.rawValue)" }

    func derivedName(_ k: StreakKey, _ user: UserID, _ kind: RecordKind) -> String {
        switch kind {
        case .member: k.memberName(user)
        case .react: k.reactName(user)
        case .comment: k.commentName(user)
        }
    }

    func tag(_ k: StreakKey, _ kind: RecordKind) -> String {
        switch kind {
        case .member: k.tag
        case .react: k.reactTag
        case .comment: k.commentTag
        }
    }

    /// One fetch for every other approved member's three derived names. Nil when the call failed (readers then use the old
    /// per-person queries, never "missing"). Reused for a few seconds, so importOthers, likes and comments share one call.
    func prefetchByName(_ id: UUID, key k: StreakKey, users: [UserID], for kind: RecordKind) async -> [String: PublicBox]? {
        if var last = byName.batch[id], !last.used.contains(kind), now().timeIntervalSince(last.at) < Self.batchReuse {
            last.used.insert(kind)
            byName.batch[id] = last
            return last.boxes
        }
        let names = users.flatMap { u in [RecordKind.member, .react, .comment].map { derivedName(k, u, $0) } }
        guard !names.isEmpty else { return [:] }
        byName.fetchCalls += 1
        guard let boxes = try? await store.fetch(recordNames: names, withPhoto: false) else { return nil }
        var map: [String: PublicBox] = [:]
        for b in boxes { map[b.recordName] = b }
        byName.batch[id] = (now(), map, [kind])
        return map
    }

    /// The records of one person and kind that a reader should open. `pre` is the batch fetch (nil: old path only).
    /// Nil means the old query failed (keep what is cached); an empty list means there is nothing.
    func boxes(_ id: UUID, key k: StreakKey, user: UserID, kind: RecordKind, pre: [String: PublicBox]?) async -> [PublicBox]? {
        let pair = pairKey(id, user, kind)
        var derived: PublicBox?
        if let pre, !byName.squatted.contains(pair), let b = pre[derivedName(k, user, kind)] {
            if b.creator == user && b.tag == tag(k, kind) { derived = b } else { byName.squatted.insert(pair) }   // a stranger's record
        }
        if let d = derived {
            let stale = now().timeIntervalSince(d.modifiedAt) > Self.staleAfter
            let due = byName.lastQuery[pair].map { now().timeIntervalSince($0) > Self.staleQueryEvery } ?? true
            if !(stale && due) { return [d] }
        }
        if derived == nil, pre != nil, kind != .member, !skipMissingLimit, let last = byName.lastQuery[pair], now().timeIntervalSince(last) < Self.missingQueryEvery {
            return []                                                  // asked recently; nothing new is known
        }
        byName.lastQuery[pair] = now()
        byName.queryCalls += 1
        guard let queried = try? await store.query(tag: tag(k, kind), creator: user) else { return derived.map { [$0] } }
        guard let d = derived else { return queried }
        return [d] + queried.filter { $0.recordName != d.recordName }
    }
}
