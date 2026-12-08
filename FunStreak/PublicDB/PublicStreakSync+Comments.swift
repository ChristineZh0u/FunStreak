import Foundation

/// Feed comments (docs/FEED_COMMENTS_PLAN.md). One sealed comments record per person per streak, under its OWN tag
/// (`commentTag`, kind `cmt`), so a build that only knows likes never touches it. Found per creator like likes. Only the
/// creator can write a record, so a comment is always its author's own. A comment is never edited: a delete is a
/// tombstone and a tombstone wins every merge.
enum CommentError: Error, Equatable {
    case notMember, empty, itemLimit, tooFast, dayLimit
}

/// One comment as the Feed shows it.
struct FeedCommentRow: Identifiable, Equatable {
    var id: String
    var userID: UserID
    var text: String
    var at: Date
    var mine: Bool
    var pending: Bool
}

extension PublicStreakSync {
    static let commentBucket = 4096
    static let commentMaxSealed = 128_000
    static let commentMaxPlain = 160_000
    static let commentMaxChars = 200, commentMaxBytes = 600
    static let maxLiveComments = 100, maxCommentEntries = 300, maxCommentsPerItem = 5
    static let commentTombstoneDays = 35
    static let commentsPerDay = 20
    static let commentGap: TimeInterval = 5
    /// A reader opens at most this many records of one creator (the lowest names): a bounded cost per member.
    static let commentRecordsPerCreator = 3

    func commentContext(_ k: StreakKey, name: String) -> BoxContext {
        BoxContext(tag: k.commentTag, recordName: name, kind: PublicEnvelope.comment, generation: k.generation)
    }

    /// One line of at most 200 characters and 600 bytes, controls and bidi marks stripped, ends trimmed. Nil when empty.
    static func cleanComment(_ raw: String) -> String? { cleanText(raw, maxChars: commentMaxChars, maxBytes: commentMaxBytes) }

    /// The same one-line cleaning for comments and check-in notes, with each one's own limits.
    static func cleanText(_ raw: String, maxChars: Int, maxBytes: Int) -> String? {
        let oneLine = raw.map { $0.isNewline ? " " : String($0) }.joined()
        let stripped = Limits.clean(oneLine, max: 2_000).trimmingCharacters(in: .whitespaces)
        var out = ""
        for ch in stripped {
            if out.count >= maxChars || out.utf8.count + String(ch).utf8.count > maxBytes { break }
            out.append(ch)
        }
        out = out.trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? nil : out
    }

    // MARK: Me

    /// Adds my comment on an item (shown at once, sent by `saveComments`). Returns its ID.
    @discardableResult
    func addComment(_ id: UUID, item: String, itemDay: LocalDay, text: String) throws -> String {
        guard let pub = streak(id)?.pub, pub.joinState == .joined else { throw CommentError.notMember }
        guard let clean = Self.cleanComment(text) else { throw CommentError.empty }
        let t = now()
        let live = pub.myComments.values.filter { !$0.deleted }
        if live.filter({ $0.item == item }).count >= Self.maxCommentsPerItem { throw CommentError.itemLimit }
        if live.contains(where: { t.timeIntervalSince($0.at) < Self.commentGap && $0.at <= t }) { throw CommentError.tooFast }
        if pub.myComments.values.filter({ t.timeIntervalSince($0.at) < 86_400 && $0.at <= t }).count >= Self.commentsPerDay { throw CommentError.dayLimit }
        let cid = UUID().uuidString.lowercased()
        edit(id) { st in
            st.pub?.myComments[cid] = FeedComment(item: item, text: clean, at: t, itemDay: itemDay)
            st.pub?.commentPending = true
        }
        return cid
    }

    /// Takes my comment back (a tombstone, so it also disappears from my other phone).
    func removeComment(_ id: UUID, comment cid: String) {
        guard var c = streak(id)?.pub?.myComments[cid], !c.deleted else { return }
        c.deleted = true; c.text = nil
        edit(id) { st in
            st.pub?.myComments[cid] = c
            st.pub?.commentPending = true
        }
    }

    /// The same rule on every phone for the same union of copies, so a comment that falls off never comes back:
    /// tombstones of items older than 35 days go; the newest 100 live comments stay (item day, then ID); 300 entries at most.
    static func pruneComments(_ all: [String: FeedComment], today: LocalDay) -> [String: FeedComment] {
        var kept = all.filter { _, c in c.deleted ? c.itemDay >= today.adding(-commentTombstoneDays) : true }
        func order(_ a: [String: FeedComment].Element, _ b: [String: FeedComment].Element) -> Bool { (a.value.itemDay, a.key) > (b.value.itemDay, b.key) }
        for (key, _) in kept.filter({ !$0.value.deleted }).sorted(by: order).dropFirst(maxLiveComments) { kept[key] = nil }
        if kept.count > maxCommentEntries {
            for (key, _) in kept.sorted(by: order).dropFirst(maxCommentEntries) { kept[key] = nil }
        }
        return kept
    }

    /// Merges with every comments record of mine on the server (my other phone), keeps the lowest record name, saves,
    /// and deletes extra or old-generation records. Pending stays on failure.
    func saveComments(_ id: UUID) async throws {
        guard let s = streak(id), let pub = s.pub, pub.joinState == .joined,
              pub.commentPending || (pub.commentGen != nil && pub.commentGen != pub.generation) else { return }
        let k = try streakKey(id, generation: pub.generation), ident = try identity(id)
        let mine = try await store.query(tag: k.commentTag, creator: pub.myUserID)
        var merged = pub.myComments
        var names: [String] = []
        for b in mine where b.creator == pub.myUserID {
            names.append(b.recordName)
            if let p = openComments(id, box: b.box, name: b.recordName, key: k, signer: ident.signingPublic) {
                merged = FeedComment.merge(merged, p.comments)
            }
        }
        merged = Self.pruneComments(merged, today: today)
        let current = pub.commentGen == k.generation ? pub.commentRecordName : nil
        let pair = "\(id.uuidString)|\(pub.myUserID)|comment"
        var name = byName.derivedDenied.contains(pair) ? (([current].compactMap { $0 } + names).min() ?? Self.newRecordName()) : k.commentName(pub.myUserID)
        let payload = CommentsPayload(streakID: id.uuidString, signingKey: ident.signingPublic, comments: merged)
        func put(_ name: String) async throws {
            let sealed = try Box.seal(try SharedCodec.encodeStrict(payload), key: k.encKey, context: commentContext(k, name: name),
                                      bucket: Self.commentBucket, max: Self.commentMaxSealed, maxPlain: Self.commentMaxPlain)
            try await store.save(recordName: name, tag: k.commentTag,
                                 box: try SharedCodec.encodeStrict(PublicEnvelope(k: PublicEnvelope.comment, body: sealed)))
            unqueueDelete(name)
        }
        do { try await put(name) } catch BackendError.permissionDenied where name == k.commentName(pub.myUserID) {
            byName.derivedDenied.insert(pair)
            name = ([current].compactMap { $0 } + names).min() ?? Self.newRecordName()
            try await put(name)
        }
        var extra = Set(names).subtracting([name])
        if let old = pub.commentRecordName, old != name { extra.insert(old) }
        queueDeletes(Array(extra))
        edit(id) { st in
            st.pub?.myComments = merged
            st.pub?.commentRecordName = name
            st.pub?.commentGen = k.generation
            st.pub?.commentPending = false
        }
        await flushDeletes()
    }

    // MARK: Everyone

    /// One query per approved member: records that open, fit the caps and carry that member's roster signing key.
    /// A bad record is skipped; a failed query keeps what this phone had. The cache is in memory only.
    func readComments(_ id: UUID) async {
        guard let s = streak(id), let pub = s.pub, pub.joinState == .joined || pub.joinState == .ended,
              let k = try? streakKey(id, generation: pub.generation) else { return }
        let members = pub.roster.filter { $0.state == .approved && $0.userID != pub.myUserID }
        var read: [UserID: [String: FeedComment]] = [:]
        var names: [UserID: String] = [:]
        let pre = await prefetchByName(id, key: k, users: Array(Set(members.map(\.userID))), for: .comment)
        for m in members {
            guard let boxes = await self.boxes(id, key: k, user: m.userID, kind: .comment, pre: pre) else { continue }
            var all: [String: FeedComment] = [:]
            var found = false
            for b in boxes.filter({ $0.creator == m.userID }).sorted(by: { $0.recordName < $1.recordName }).prefix(Self.commentRecordsPerCreator) {
                guard let p = openComments(id, box: b.box, name: b.recordName, key: k, signer: m.signingKey) else { continue }
                all = FeedComment.merge(all, p.comments)
                found = true
            }
            if found {
                read[m.userID] = Self.pruneComments(all, today: today)
                names[m.userID] = boxes.filter { $0.creator == m.userID }.map(\.recordName).min()
            }
        }
        let approved = Set(members.map(\.userID))
        var cache = commentCache[id] ?? [:]
        for (u, c) in read { cache[u] = c }
        for u in Array(cache.keys) where !approved.contains(u) { cache[u] = nil }     // removed, left or never approved
        commentCache[id] = cache
        var known = commentRecordNames[id] ?? [:]
        for (u, n) in names { known[u] = n }
        commentRecordNames[id] = known.filter { approved.contains($0.key) }
        // My other phone's comments: merged in unless I have unsent changes.
        if let mine = try? await store.query(tag: k.commentTag, creator: pub.myUserID), streak(id)?.pub?.commentPending == false,
           let ident = try? identity(id) {
            var merged = streak(id)?.pub?.myComments ?? [:]
            for b in mine where b.creator == pub.myUserID {
                if let p = openComments(id, box: b.box, name: b.recordName, key: k, signer: ident.signingPublic) {
                    merged = FeedComment.merge(merged, p.comments)
                }
            }
            let final = Self.pruneComments(merged, today: today)
            edit(id) { $0.pub?.myComments = final }
        }
    }

    /// Opens one comments record and checks everything a stranger could forge: kind, size, key, streak, signer, and each
    /// comment (IDs, text length, item key shape, a day that makes sense). A comment that fails is dropped alone.
    func openComments(_ id: UUID, box: Data, name: String, key k: StreakKey, signer: Data) -> CommentsPayload? {
        guard box.count <= Self.commentMaxSealed + 1024, let outer: PublicEnvelope = SharedCodec.decode(box), outer.k == PublicEnvelope.comment,
              let plain = try? Box.open(outer.body, key: k.encKey, context: commentContext(k, name: name), bucket: Self.commentBucket,
                                        max: Self.commentMaxSealed, maxPlain: Self.commentMaxPlain),
              let p: CommentsPayload = SharedCodec.decode(plain), p.streakID == id.uuidString, p.signingKey == signer else { return nil }
        let t = now(), tomorrow = today.adding(1)
        var out: [String: FeedComment] = [:]
        for (cid, c) in p.comments.prefix(Self.maxCommentEntries * 2) {
            guard cid.count <= 64, c.item.count <= 32, c.itemDay <= tomorrow else { continue }
            var c = c
            c.at = min(c.at, t.addingTimeInterval(86_400))
            if c.deleted { c.text = nil } else {
                guard let text = c.text, let clean = Self.cleanComment(text) else { continue }
                c.text = clean
            }
            out[cid] = c
        }
        // At most 5 live per item per person: the newest stay.
        for group in Dictionary(grouping: out.filter { !$0.value.deleted }, by: { $0.value.item }).values where group.count > Self.maxCommentsPerItem {
            for (cid, _) in group.sorted(by: { ($0.value.at, $0.key) > ($1.value.at, $1.key) }).dropFirst(Self.maxCommentsPerItem) { out[cid] = nil }
        }
        return CommentsPayload(streakID: p.streakID, signingKey: p.signingKey, comments: out)
    }

    /// The live comments on an item: approved members and me, never hidden people, oldest first.
    func comments(_ id: UUID, item: String) -> [FeedCommentRow] {
        guard let s = streak(id), let pub = s.pub else { return [] }
        let hidden = Set(local.snapshot.hiddenPhotoCreators)
        let approved = Set(pub.roster.filter { $0.state == .approved }.map(\.userID))
        var rows: [FeedCommentRow] = []
        for (u, all) in commentCache[id] ?? [:] where approved.contains(u) && !hidden.contains(u) {
            for (cid, c) in all where c.item == item && !c.deleted {
                if let text = c.text { rows.append(FeedCommentRow(id: cid, userID: u, text: text, at: c.at, mine: false, pending: false)) }
            }
        }
        for (cid, c) in pub.myComments where c.item == item && !c.deleted {
            if let text = c.text { rows.append(FeedCommentRow(id: cid, userID: pub.myUserID, text: text, at: c.at, mine: true, pending: pub.commentPending)) }
        }
        return rows.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
    }

    /// How many comments an item has, for the card.
    func commentCount(_ id: UUID, item: String) -> Int { comments(id, item: item).count }
}
