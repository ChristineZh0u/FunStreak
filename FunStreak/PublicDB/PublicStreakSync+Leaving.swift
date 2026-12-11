import Foundation

/// Plan B P4 (docs/PUBLIC_DB_PLAN.md V2.1, V2.4): leave, end, remove, hand-off, takeover, dead records, delete all.
/// Plain truth (review finding 9): nobody can change or delete someone else's record. The owner's signed hub is the
/// only source of who is in; each phone deletes its own dead records; the rest waits for the developer purge.
extension PublicStreakSync {
    // MARK: Me: leave

    /// Leaves. A member writes a tombstone (my record with `leftDay`) and waits for the owner's hub to show it (or 30
    /// days), then deletes its own records and keys. An owner with others first hands the streak to the oldest member
    /// with a signed hub. An owner alone deletes everything at once. My own habit and its history always stay.
    func leave(_ id: UUID) async throws {
        guard let s = streak(id), var pub = s.pub else { return }
        if pub.joinState != .joined {                                   // requested / declined / removed / ended
            await cleanUpMine(id, keepCopy: false)
            return
        }
        if pub.isOwner {
            guard let next = Self.successor(pub.roster, excluding: [pub.myUserID]) else {
                await cleanUpMine(id, keepCopy: false)                  // alone: nothing to hand over
                return
            }
            // A build that cannot judge the majority rule must not become the owner (R6: the hand-off guard). A member
            // whose record was never read yet is unknown, and is refused too: they would see the group read-only.
            if Self.isOutdatedSuccessor(next, in: s) { throw PublicSyncError.successorOutdated }
            pub.roster = pub.roster.map { m in
                guard m.userID == pub.myUserID, m.state == .approved else { return m }
                var m = m; m.state = .left; m.leftDay = today; return m
            }
            try await cloudStep(.saveHubRecords) { try await writeHub(s, pub: &pub, successor: next) }
        }
        try await cloudStep(.publish) { try await publishMine(id, leftDay: today) }
        let final = pub
        edit(id) { st in
            st.pub = final
            st.pub?.joinState = .leaving
            st.pub?.leftAt = now()
        }
    }

    /// A majority group's successor publishes no own target: an older build.
    static func isOutdatedSuccessor(_ next: PublicMember, in s: SharedStreak) -> Bool {
        guard s.goal.usesMajority else { return false }
        let row = s.members.last { $0.userID == next.userID && $0.leftDay == nil }
        return row?.targets == nil
    }

    /// The oldest approved member by join time (then iCloud ID), the one successor every phone agrees on.
    static func successor(_ roster: [PublicMember], excluding: Set<UserID>) -> PublicMember? {
        roster.filter { $0.state == .approved && !excluding.contains($0.userID) }
            .min { ($0.joinedAt, $0.userID) < ($1.joinedAt, $1.userID) }
    }

    /// A leaver: done once the hub shows me out, a successor took over, it ended, or 30 days passed.
    func finishLeaving(_ id: UUID) async throws {
        guard let s = streak(id), let pub = s.pub else { return }
        var done = pub.leftAt.map { now().timeIntervalSince($0) >= SharedStreakSharing.abandonAfter } ?? true
        if !done, let k = try? streakKey(id, generation: pub.generation) {
            // Only the owner's and the successor's records: never an open query a stranger could flood (code review #4).
            var boxes: [PublicBox] = []
            let creators = [pub.ownerUserID, Self.successor(pub.roster, excluding: [pub.ownerUserID])?.userID].compactMap { $0 }
            for c in Set(creators) { boxes += (try? await store.query(tag: k.tag, creator: c)) ?? [] }
            for b in boxes {
                guard let outer: PublicEnvelope = SharedCodec.decode(b.box), outer.k == PublicEnvelope.hub,
                      let env = try? SignedEnvelope.decode(outer.body), env.epoch > pub.epoch || pub.isOwner,
                      let signer = pub.roster.first(where: { $0.signingKey == env.signer && $0.userID == b.creator }),
                      env.isValid(tag: k.tag, expectedSigner: signer.signingKey),
                      let hub = openHub((env, b), key: k, id: id) else { continue }
                let meOut = hub.roster.contains { $0.userID == pub.myUserID && $0.state != .approved }
                    || !hub.roster.contains { $0.userID == pub.myUserID }
                if hub.goal.endedDay != nil || (meOut && signer.userID != pub.myUserID) { done = true }
            }
        }
        if done { await cleanUpMine(id, keepCopy: false) }
    }

    /// Deletes my records for this streak (member, request, and the owner's hub and invite), my subscriptions and
    /// keys. `keepCopy`: the streak stays on this phone, read-only (removed, ended); otherwise it goes.
    func cleanUpMine(_ id: UUID, keepCopy: Bool) async {
        guard let s0 = streak(id), let pub = s0.pub else { return }
        // P9: my photo records go first (queued, so an offline phone deletes them later), then the record listing them.
        queueDeletes(pub.myPhotos.map(\.name))                 // first in the queue, so deleted first
        for p in photos.pending(id) { photos.removePending(p.ref.name) }
        for name in (s0.photos.map(\.name) + pub.myPhotos.map(\.name)) { photos.uncache(name) }
        edit(id) { $0.photos = []; $0.pub?.myPhotos = []; $0.pub?.myComments = [:]; $0.pub?.commentPending = false }
        commentCache[id] = nil
        // Every other record name is queued in the data file BEFORE keys and state go (code review #7): a failed delete
        // is retried on each sync until it worked. Deleting by name needs no key.
        let hubs = pub.isOwner || pub.joinState == .leaving ? [pub.hubRecordName] + pub.hubNames.values.map { $0 } : []
        let names = Array(Set(([pub.myRecordName, pub.requestRecordName, pub.inviteRecordName, pub.reactRecordName, pub.commentRecordName] + hubs).compactMap({ $0 })))
            + pub.myPhotos.map(\.name) + pub.answerRecords
        queueDeletes(names)
        await flushDeletes()
        let left = Set(local.snapshot.recordDeletes).intersection(names)
        if let k = try? streakKey(id, generation: pub.generation) { await unsubscribeData(k) }      // member, likes, comments, photos
        await dropJoinSubscriptions(pub)
        // Keys go only once every record delete worked; otherwise flushDeletes removes them later (code review #7).
        if left.isEmpty { deleteKeys(id) } else { local.update { $0.keyCleanups[id.uuidString] = Array(left) } }
        if keepCopy { return }
        local.update { d in d.sharedStreaks.removeAll { $0.id == id } }
    }

    func deleteKeys(_ id: UUID) {
        for prefix in KeyAccount.all(id) { for account in keys.accounts(prefix: prefix) { keys.delete(account) } }
    }

    // MARK: Owner: end, remove

    /// Ends it for everyone: the final periods and the end day go out in a signed hub; each phone keeps a read-only copy.
    /// The invite goes at once (new requests make no sense); the hub stays 30 days so late phones can read the end.
    func end(_ id: UUID) async throws {
        guard var s = streak(id), var pub = s.pub, pub.isOwner, pub.joinState == .joined else { throw PublicSyncError.notOwner }
        s.endedDay = today
        try await cloudStep(.saveHubRecords) { try await writeHub(s, pub: &pub) }
        if let invite = pub.inviteRecordName { try? await store.delete(recordName: invite) }
        await dropJoinSubscriptions(pub)                        // my member record stays with the hub for the late phones
        queueDeletes(pub.answerRecords)
        pub.answerRecords = []
        // The group is over: my photos and my likes record go now. Every member does the same when they read the end hub.
        queueDeletes(pub.myPhotos.map(\.name) + [pub.reactRecordName, pub.commentRecordName].compactMap { $0 })
        for p in pub.myPhotos { photos.uncache(p.name) }
        for p in photos.pending(id) { photos.removePending(p.ref.name) }
        pub.myPhotos = []
        pub.reactRecordName = nil
        pub.commentRecordName = nil
        let final = pub
        edit(id) { st in
            st.photos = []
            st.endedDay = s.endedDay
            st.pub = final
            st.pub?.joinState = .ended
            st.pub?.endedAt = now()
            st.pub?.inviteRecordName = nil
        }
        await flushDeletes()
    }

    /// The owner keeps the ended hub 30 days, then deletes it.
    func ownerAfterEnd(_ id: UUID) async throws {
        guard let pub = streak(id)?.pub, let at = pub.endedAt, now().timeIntervalSince(at) >= SharedStreakSharing.abandonAfter else { return }
        await cleanUpMine(id, keepCopy: true)
        edit(id) { $0.pub = nil }
    }

    /// Takes someone out: the last hub of this key says `removed`, and the next key (P6 rotation) is wrapped only for
    /// the people still in, so they stop counting at once on every phone and cannot read anything written after.
    func remove(_ id: UUID, user: UserID) async throws {
        guard let s = streak(id), var pub = s.pub, pub.isOwner, pub.joinState == .joined else { throw PublicSyncError.notOwner }
        guard user != pub.myUserID, pub.roster.contains(where: { $0.userID == user && $0.state == .approved }) else { return }
        pub.roster = pub.roster.map { m in
            guard m.userID == user, m.state == .approved else { return m }
            var m = m; m.state = .removed; m.leftDay = today; return m
        }
        try await rotateKey(s, pub: &pub)
        let final = pub
        edit(id) { $0.pub = final }
        try await reconcile(id)
    }

    /// Owner: people whose tombstone says they left are marked left in the signed hub.
    func recordLeavers(_ id: UUID, _ leavers: [UserID: LocalDay]) async throws {
        guard let s = streak(id), var pub = s.pub, pub.isOwner else { return }
        var changed = false
        pub.roster = pub.roster.map { m in
            guard let day = leavers[m.userID], m.state == .approved, m.userID != pub.myUserID else { return m }
            changed = true
            var m = m; m.state = .left; m.leftDay = day; return m
        }
        guard changed else { return }
        try await cloudStep(.saveHubRecords) { try await writeHub(s, pub: &pub) }
        try await cloudStep(.publicSave) { try await writeInvite(s, pub: &pub) }       // no wrap for them any more
        let final = pub
        edit(id) { $0.pub = final }
    }

    // MARK: Reading the owner's decisions

    /// After a hub was applied: am I out, has it ended, is there a hand-off?
    func afterHub(_ id: UUID, _ hub: HubPayload) async throws {
        guard let pub = streak(id)?.pub else { return }
        if hub.goal.endedDay != nil {
            try? await publishMine(id)                                  // my last days go out first
            _ = try? await importOthers(id)                             // and everyone's last days come in
            await cleanUpMine(id, keepCopy: true)
            edit(id) { $0.pub?.joinState = .ended }
            return
        }
        if let mine = hub.roster.last(where: { $0.userID == pub.myUserID }), mine.state == .removed {
            await cleanUpMine(id, keepCopy: true)
            edit(id) { st in
                st.pub?.joinState = .removed
                if let i = st.members.lastIndex(where: { $0.memberID == AppData.meID }) { st.members[i].leftDay = mine.leftDay ?? self.today }
            }
            return
        }
        if let key = hub.successorKey, let user = hub.successorUserID,
           hub.roster.contains(where: { $0.userID == user && $0.signingKey == key && $0.state == .approved }) {
            // Signed by the current owner: pin the successor. If it is me, I take over now.
            edit(id) { $0.pub?.ownerSigningKey = key; $0.pub?.ownerUserID = user }
            if user == pub.myUserID { try await takeOver(id, previousOwner: pub.ownerUserID) }
        }
    }

    /// The owner's hub is missing (deleted after a hand-off) or 30 days quiet: the deterministic successor takes over;
    /// everyone else accepts a hub only from that successor, signed by their roster key, with a higher epoch.
    func considerTakeover(_ id: UUID, ownerHubMissing: Bool) async throws {
        guard let s = streak(id), let pub = s.pub, s.endedDay == nil,
              let next = Self.successor(pub.roster, excluding: [pub.ownerUserID]) else { return }
        if next.userID == pub.myUserID {
            // A missing hub may be lag or a network failure: take over only after 24 h of "missing" across at least two
            // syncs, and only when a second look (which must succeed: errors propagate) still finds nothing.
            if ownerHubMissing {
                guard let since = pub.hubMissingSince else { edit(id) { $0.pub?.hubMissingSince = self.now() }; return }
                guard now().timeIntervalSince(since) >= Self.missingBeforeTakeover else { return }
                let k = try streakKey(id, generation: pub.generation)
                let again = try await store.query(tag: k.tag, creator: pub.ownerUserID)
                guard !again.contains(where: { (SharedCodec.decode($0.box) as PublicEnvelope?)?.k == PublicEnvelope.hub }) else {
                    edit(id) { $0.pub?.hubMissingSince = nil }
                    return
                }
            }
            edit(id) { $0.pub?.ownerSigningKey = next.signingKey; $0.pub?.ownerUserID = next.userID }
            try await takeOver(id, previousOwner: pub.ownerUserID)
            return
        }
        let k = try streakKey(id, generation: pub.generation)
        let boxes = (try? await store.query(tag: k.tag, creator: next.userID)) ?? []
        guard let found = newestSigned(boxes, kind: PublicEnvelope.hub, tag: k.tag, signer: next.signingKey, minEpoch: pub.epoch + 1),
              let hub = openHub(found, key: k, id: id) else { return }
        edit(id) { $0.pub?.ownerSigningKey = next.signingKey; $0.pub?.ownerUserID = next.userID }
        apply(hub, epoch: found.0.epoch, to: id)
        try await afterHub(id, hub)
    }

    /// I am the new owner: my own hub (epoch + 1) and my own invite under the same join tag, both signed by me.
    /// The previous owner is marked left (after a hand-off they already are). Old links name the old owner's key, so
    /// they stop working: share a new one.
    func takeOver(_ id: UUID, previousOwner: UserID) async throws {
        guard let s = streak(id), var pub = s.pub else { return }
        let me = try identity(id)
        pub.ownerUserID = pub.myUserID
        pub.ownerSigningKey = me.signingPublic
        pub.hubRecordName = Self.newRecordName()
        pub.inviteRecordName = Self.newRecordName()
        pub.requests = []
        pub.roster = pub.roster.map { m in
            guard m.userID == previousOwner, m.state == .approved else { return m }
            var m = m; m.state = .left; m.leftDay = self.today; return m
        }
        try await cloudStep(.saveHubRecords) { try await writeHub(s, pub: &pub) }
        try? await cloudStep(.publicSave) { try await writeInvite(s, pub: &pub) }
        let final = pub
        edit(id) { $0.pub = final }
    }

    // MARK: Everything

    /// "Delete all my shared data" (App Store 5.1.1(v)): leave every streak (an owner with others hands over), then
    /// delete every record I ever created, whatever the tag, and every key. My habits and their history stay;
    /// shared streaks stay as local, unshared copies.
    func deleteAllMyData() async throws {
        for s in local.snapshot.sharedStreaks where s.pub?.joinState == .joined { try? await leave(s.id) }
        // Every record I made, by creator, queued first; keys and state go only when every delete worked (code review #7).
        queueDeletes(try await store.queryMine().map(\.recordName))
        await flushDeletes()
        guard local.snapshot.recordDeletes.isEmpty else { throw PublicSyncError.deleteIncomplete }
        for s in local.snapshot.sharedStreaks where s.pub != nil {
            if let k = try? streakKey(s.id, generation: s.pub!.generation) { await unsubscribeData(k) }
            await dropJoinSubscriptions(s.pub!)
        }
        for account in keys.accounts(prefix: "") { keys.delete(account) }
        local.update { d in
            d.sharedStreaks.removeAll { $0.pub?.joinState == .leaving }
            for i in d.sharedStreaks.indices { d.sharedStreaks[i].pub = nil; d.sharedStreaks[i].photos = [] }
        }
    }

}
