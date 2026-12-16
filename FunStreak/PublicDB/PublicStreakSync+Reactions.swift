import Foundation

/// Feed F3 (docs/FEED_PLAN.md 2, v2 #2, #3, #4, #8, #9): likes. One sealed reactions record per person per streak,
/// under the per-generation `reactTag`, found PER CREATOR (one query per roster member, never an open query a member
/// could flood). Only the creator can write a record, so a like is always that person's own.
extension PublicStreakSync {
    static let reactBucket = 4096
    static let reactMaxSealed = 32_000
    static let reactMaxPlain = 64_000
    static let maxLiveLikes = 150
    static let maxLikeEntries = 300
    static let likeLifeDays = 30, tombstoneDays = 35
    /// A person whose record is not found keeps their cached likes this long (a key change, lag).
    static let reactCacheKeep: TimeInterval = 2 * 86_400

    func reactContext(_ k: StreakKey, name: String) -> BoxContext {
        BoxContext(tag: k.reactTag, recordName: name, kind: PublicEnvelope.react, generation: k.generation)
    }

    // MARK: Me

    /// Flips my heart on an item (local at once; `saveReactions` sends it). Returns the new state.
    @discardableResult
    func toggleLike(_ id: UUID, item: String, itemDay: LocalDay) -> Bool {
        guard let pub = streak(id)?.pub, pub.joinState == .joined else { return false }
        let on = !(pub.myLikes[item]?.on ?? false)
        let v = (pub.myLikes.values.map(\.v).max() ?? 0) + 1
        edit(id) { st in
            st.pub?.myLikes[item] = FeedLike(on: on, v: v, at: self.now(), itemDay: itemDay)
            st.pub?.reactPending = true
        }
        return on
    }

    /// Merges with every reactions record of mine on the server (another phone of my Apple ID may have written one),
    /// keeps the lowest record name, saves, and deletes extra or old-generation records. Pending stays on failure.
    func saveReactions(_ id: UUID) async throws {
        guard let s = streak(id), let pub = s.pub, pub.joinState == .joined,
              pub.reactPending || (pub.reactGen != nil && pub.reactGen != pub.generation) else { return }   // unsent, or a key change
        let k = try streakKey(id, generation: pub.generation), ident = try identity(id)
        let mine = try await store.query(tag: k.reactTag, creator: pub.myUserID)
        var merged = pub.myLikes
        var nudges = pub.myNudges
        var names: [String] = []
        for b in mine where b.creator == pub.myUserID {
            names.append(b.recordName)
            if let p = openReactions(id, box: b.box, name: b.recordName, key: k, signer: ident.signingPublic) {
                merged = FeedLike.merge(merged, p.likes)
                nudges = Self.mergeNudges(nudges, p.nudges ?? [:])        // my other phone's nudges
            }
        }
        merged = Self.prune(merged, today: today)
        nudges = Self.pruneNudges(nudges, today: today)
        let current = pub.reactGen == k.generation ? pub.reactRecordName : nil
        let pair = "\(id.uuidString)|\(pub.myUserID)|react"
        var name = byName.derivedDenied.contains(pair) ? (([current].compactMap { $0 } + names).min() ?? Self.newRecordName()) : k.reactName(pub.myUserID)
        let payload = ReactionsPayload(streakID: id.uuidString, signingKey: ident.signingPublic, likes: merged,
                                       nudges: nudges.isEmpty ? nil : nudges)
        func put(_ name: String) async throws {
            let sealed = try Box.seal(try SharedCodec.encodeStrict(payload), key: k.encKey, context: reactContext(k, name: name),
                                      bucket: Self.reactBucket, max: Self.reactMaxSealed, maxPlain: Self.reactMaxPlain)
            try await store.save(recordName: name, tag: k.reactTag,
                                 box: try SharedCodec.encodeStrict(PublicEnvelope(k: PublicEnvelope.react, body: sealed)))
            unqueueDelete(name)
        }
        do { try await put(name) } catch BackendError.permissionDenied where name == k.reactName(pub.myUserID) {
            byName.derivedDenied.insert(pair)                          // a stranger holds my derived name: keep a random one
            name = ([current].compactMap { $0 } + names).min() ?? Self.newRecordName()
            try await put(name)
        }
        var extra = Set(names).subtracting([name])
        if let old = pub.reactRecordName, old != name { extra.insert(old) }    // a record of an older key, or a lost race
        queueDeletes(Array(extra))
        edit(id) { st in
            st.pub?.myLikes = merged
            st.pub?.myNudges = nudges
            st.pub?.reactRecordName = name
            st.pub?.reactGen = k.generation
            st.pub?.reactPending = false
        }
        await flushDeletes()
    }

    // MARK: Nudges

    static let maxNudges = SharedStreakSharing.inviteCap + 1

    /// The later day wins per friend.
    static func mergeNudges(_ a: [String: LocalDay], _ b: [String: LocalDay]) -> [String: LocalDay] {
        a.merging(b) { max($0, $1) }
    }

    /// Only today's and yesterday's nudges are kept and sent, at most one per member.
    static func pruneNudges(_ n: [String: LocalDay], today: LocalDay) -> [String: LocalDay] {
        let kept = n.filter { $0.value >= today.adding(-1) && $0.value <= today }
        return Dictionary(uniqueKeysWithValues: kept.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(maxNudges).map { ($0.key, $0.value) })
    }

    /// Who I may nudge now: an approved member who is not me, not hidden, and not nudged by me today.
    func canNudge(_ id: UUID, user: UserID) -> Bool {
        guard let pub = streak(id)?.pub, pub.joinState == .joined, user != pub.myUserID else { return false }
        guard pub.roster.contains(where: { $0.userID == user && $0.state == .approved }) else { return false }
        guard !local.snapshot.hiddenPhotoCreators.contains(user) else { return false }
        return pub.myNudges[user] != today
    }

    /// Marks the nudge (sent with my reactions record at the next save). False when it is not allowed.
    @discardableResult
    func nudge(_ id: UUID, user: UserID) -> Bool {
        guard canNudge(id, user: user) else { return false }
        let day = today
        edit(id) { st in
            st.pub?.myNudges[user] = day
            st.pub?.reactPending = true
        }
        return true
    }

    /// Expired entries go; at most `maxLiveLikes` live likes and `maxLikeEntries` in all, oldest item first (#4).
    static func prune(_ likes: [String: FeedLike], today: LocalDay) -> [String: FeedLike] {
        var kept = likes.filter { _, l in l.on ? l.itemDay >= today.adding(-likeLifeDays) : l.itemDay >= today.adding(-tombstoneDays) }
        let live = kept.filter { $0.value.on }.sorted { ($0.value.itemDay, $0.key) > ($1.value.itemDay, $1.key) }
        for (key, _) in live.dropFirst(maxLiveLikes) { kept[key] = nil }
        if kept.count > maxLikeEntries {
            for (key, _) in kept.sorted(by: { ($0.value.itemDay, $0.key) > ($1.value.itemDay, $1.key) }).dropFirst(maxLikeEntries) { kept[key] = nil }
        }
        return kept
    }

    // MARK: Everyone

    /// One query per approved member (and me, for my other phone): records that open, fit the caps and carry that
    /// member's roster signing key. A bad record is skipped; a failed query keeps what this phone had.
    func readReactions(_ id: UUID) async {
        guard let s = streak(id), let pub = s.pub, pub.joinState == .joined || pub.joinState == .ended,
              let k = try? streakKey(id, generation: pub.generation) else { return }
        let members = pub.roster.filter { $0.state == .approved }
        var read: [String: [String: FeedLike]] = [:]
        var nudgedMe: [UserID: LocalDay] = [:]
        var myOtherNudges: [String: LocalDay] = [:]
        var queried = Set<String>()
        let pre = await prefetchByName(id, key: k, users: Array(Set(members.map(\.userID).filter { $0 != pub.myUserID })), for: .react)
        for m in members {
            guard let boxes = m.userID == pub.myUserID ? (try? await store.query(tag: k.reactTag, creator: m.userID))
                    : await self.boxes(id, key: k, user: m.userID, kind: .react, pre: pre) else { continue }
            queried.insert(m.userID)
            var likes: [String: FeedLike] = [:]
            var found = false
            for b in boxes where b.creator == m.userID {                    // union of all records of one creator (#3)
                guard let p = openReactions(id, box: b.box, name: b.recordName, key: k, signer: m.signingKey) else { continue }
                likes = FeedLike.merge(likes, p.likes)
                found = true
                if m.userID == pub.myUserID { myOtherNudges = Self.mergeNudges(myOtherNudges, p.nudges ?? [:]) }
                else if let d = p.nudges?[pub.myUserID], d >= today.adding(-1), d <= today { nudgedMe[m.userID] = max(nudgedMe[m.userID] ?? d, d) }
            }
            if found { read[m.userID] = Self.prune(likes, today: today) }
        }
        let t = now(), approved = Set(members.map(\.userID)), day = today
        // Nudges to me, from approved members only (memory only, like comments); people who left drop out.
        nudgeCache[id] = nudgedMe.filter { approved.contains($0.key) && $0.key != pub.myUserID }
        edit(id) { st in
            for (u, likes) in read where u != pub.myUserID {
                st.reactions[u] = likes
                st.reactionsSeenAt[u] = t
            }
            // Not found this time: keep the cache 2 days (lag, key change); never for people no longer approved (#9).
            for u in Array(st.reactions.keys) {
                let keep = approved.contains(u) && u != pub.myUserID
                    && (read[u] != nil || !queried.contains(u) || t.timeIntervalSince(st.reactionsSeenAt[u] ?? .distantPast) < Self.reactCacheKeep)
                if !keep { st.reactions[u] = nil; st.reactionsSeenAt[u] = nil }
            }
            // My other phone's likes: merged in unless I have unsent changes (those win at the next save anyway).
            if let mine = read[pub.myUserID], st.pub?.reactPending == false {
                let local = st.pub?.myLikes ?? [:]
                st.pub?.myLikes = FeedLike.merge(local, mine)
                let localNudges = st.pub?.myNudges ?? [:]
                st.pub?.myNudges = Self.pruneNudges(Self.mergeNudges(localNudges, myOtherNudges), today: day)
            }
        }
    }

    func openReactions(_ id: UUID, box: Data, name: String, key k: StreakKey, signer: Data) -> ReactionsPayload? {
        guard box.count <= Self.reactMaxSealed + 1024, let outer: PublicEnvelope = SharedCodec.decode(box), outer.k == PublicEnvelope.react,
              let plain = try? Box.open(outer.body, key: k.encKey, context: reactContext(k, name: name), bucket: Self.reactBucket,
                                        max: Self.reactMaxSealed, maxPlain: Self.reactMaxPlain),
              let p: ReactionsPayload = SharedCodec.decode(plain), p.streakID == id.uuidString, p.signingKey == signer else { return nil }
        return ReactionsPayload(streakID: p.streakID, signingKey: p.signingKey, likes: Dictionary(uniqueKeysWithValues: p.likes.prefix(Self.maxLikeEntries).map { ($0.key, $0.value) }),
                                nudges: p.nudges.map { Dictionary(uniqueKeysWithValues: $0.prefix(Self.maxNudges).map { ($0.key, $0.value) }) })
    }

    /// Who likes an item: approved members (and me), without hidden people.
    func likers(_ id: UUID, item: String) -> [UserID] {
        guard let s = streak(id), let pub = s.pub else { return [] }
        let hidden = Set(local.snapshot.hiddenPhotoCreators)
        let approved = Set(pub.roster.filter { $0.state == .approved }.map(\.userID))
        var users = s.reactions.compactMap { u, likes in likes[item]?.on == true && approved.contains(u) && !hidden.contains(u) ? u : nil }
        if pub.myLikes[item]?.on == true { users.append(pub.myUserID) }
        return users.sorted()
    }
}
