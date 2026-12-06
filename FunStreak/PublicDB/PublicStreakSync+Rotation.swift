import Foundation

/// Plan B P6 (docs/PUBLIC_DB_PLAN.md V2.4, D3): a new streak key after someone is taken out, and a new invite link.
/// Rotation: the owner closes the old generation with a last signed hub that carries the next key, wrapped only for the
/// people still in; then the new hub goes out under the new tag. A removed person reads the last old hub (it says
/// "removed") and has no wrap for the next key, so nothing written after that is readable for them.
extension PublicStreakSync {
    /// Hubs of the last 3 generations stay, so a phone that was offline over two rotations can still walk forward.
    static let hubsKept = 3

    /// Owner: a new streak key for everyone still in.
    func rotate(_ id: UUID) async throws {
        guard let s = streak(id), var pub = s.pub, pub.isOwner, pub.joinState == .joined else { throw PublicSyncError.notOwner }
        try await rotateKey(s, pub: &pub)
        let final = pub
        edit(id) { $0.pub = final }
        try? await publishMine(id)                       // same record name, new tag: my old-generation record is gone
    }

    /// The writes of a rotation. The caller saves `pub` locally once this returns.
    func rotateKey(_ s: SharedStreak, pub: inout PublicShare) async throws {
        let old = try streakKey(s.id, generation: pub.generation)
        // A retry after a failed rotation reuses the key it already made, so members who moved already are not stranded.
        let next = (try? streakKey(s.id, generation: old.generation + 1)) ?? StreakKey.random(generation: old.generation + 1)
        try keys.set(next.raw, for: KeyAccount.streakKey(s.id, generation: next.generation))
        let nextName = pub.nextHubName ?? streak(s.id)?.pub?.nextHubName ?? Self.newRecordName()
        pub.nextHubName = nextName
        edit(s.id) { $0.pub?.nextHubName = nextName }            // kept even if a save below fails
        var wraps: [String: Data] = [:]
        for m in pub.roster where m.state == .approved && m.userID != pub.myUserID {
            wraps[Self.keyID(m.signingKey)] = try SealedToKey.wrap(next, for: m.agreementKey, streak: s.id)
        }
        // 1. The new hub first, so a member never learns of a generation whose hub is not written yet (that would
        //    look like "owner hub gone" and start the takeover check). It gets the higher epoch of the two.
        pub.hubClosedAt[old.generation] = now()                 // closing now: the new hub's key chain carries it
        let base = pub.epoch, oldName = pub.hubRecordName
        pub.generation = next.generation
        pub.hubRecordName = nextName
        pub.epoch = base + 1
        try await cloudStep(.saveHubRecords) { try await writeHub(s, pub: &pub) }          // signed at base + 2
        // 2. The last hub of the old key, pointing at the new one.
        pub.generation = old.generation
        pub.hubRecordName = oldName
        pub.epoch = base
        try await cloudStep(.saveHubRecords) { try await writeHub(s, pub: &pub, next: (next.generation, wraps)) }  // base + 1
        // 3. Back on the new key: the invite with the new wraps (none for whoever is out).
        pub.generation = next.generation
        pub.hubRecordName = nextName
        pub.epoch = base + 2
        pub.publishedDigest = nil
        try await cloudStep(.publicSave) { try await writeInvite(s, pub: &pub) }
        pub.nextHubName = nil
        await pruneHubs(&pub, id: s.id)
        try? await store.subscribe(tag: next.tag)
        try? await store.unsubscribe(tag: old.tag)
    }

    /// Owner: deletes closed hubs past the last 3 generations that were closed 30+ days ago.
    func pruneHubs(_ pub: inout PublicShare, id: UUID) async {
        for (g, name) in pub.hubNames where g <= pub.generation - Self.hubsKept {
            guard let closed = pub.hubClosedAt[g], now().timeIntervalSince(closed) >= SharedStreakSharing.abandonAfter else { continue }
            try? await store.delete(recordName: name)
            pub.hubNames[g] = nil
            pub.hubClosedAt[g] = nil
        }
        // Old keys stay as long as photos stay (forever now); with a retention set, they go that long after their generation closed.
        for (g, closed) in pub.hubClosedAt where !Self.photoAlive(since: closed, now: now()) {
            keys.delete(KeyAccount.streakKey(id, generation: g))
        }
    }

    /// Owner, on each sync: the same clean-up, saved locally when something went.
    func pruneHubs(_ id: UUID) async {
        guard var pub = streak(id)?.pub, pub.isOwner else { return }
        let before = pub.hubNames
        await pruneHubs(&pub, id: id)
        guard pub.hubNames != before else { return }
        let final = pub
        edit(id) { $0.pub = final }
    }

    /// Member: the hub I read closes its generation. Take my wrap of the next key, move my record and my subscription
    /// to the new tag, and forget the old key. False when there is no wrap for me (I am out, or it is not for me).
    func moveToNextGeneration(_ id: UUID, _ hub: HubPayload) async throws -> Bool {
        // Exactly one step (code review #23): a signed hub cannot send a phone looking for generation 999999.
        guard let pub = streak(id)?.pub, pub.joinState == .joined, let n = hub.nextGeneration, n == pub.generation + 1 else { return false }
        let ident = try identity(id)
        guard let wrapped = hub.nextWraps[Self.keyID(ident.signingPublic)],
              let k = try? SealedToKey.unwrap(wrapped, with: ident.agreement, streak: id), k.generation == n else { return false }
        let old = try streakKey(id, generation: pub.generation)
        try keys.set(k.raw, for: KeyAccount.streakKey(id, generation: n))
        edit(id) { $0.pub?.generation = n; $0.pub?.publishedDigest = nil; $0.pub?.generationMovedAt = self.now() }
        try? await store.subscribe(tag: k.tag)
        try? await store.unsubscribe(tag: old.tag)
        try? await publishMine(id)                       // saves my record under the new tag (same name)
        // The old key stays for photos until the hub's key chain stops listing it (absorbKeyChain).
        return true
    }

    /// Owner: "Reset invite link". A new invite secret, join tag and invite record; the old invite is deleted, so old
    /// links stop working. The streak key stays (people already in are not affected). Requests still waiting under the
    /// old link are dropped: those people ask again with the new link.
    func resetInviteLink(_ id: UUID) async throws -> JoinLink {
        guard let s = streak(id), var pub = s.pub, pub.isOwner, pub.joinState == .joined else { throw PublicSyncError.notOwner }
        let oldTag = pub.joinTag, oldRequestTag = pub.requestTag, oldName = pub.inviteRecordName, oldSecret = keys.get(KeyAccount.invite(id))
        let kj = InviteSecret.random()
        try keys.set(kj.raw, for: KeyAccount.invite(id))
        pub.joinTag = kj.joinTag
        pub.requestTag = kj.requestTag
        pub.inviteRecordName = Self.newRecordName()
        pub.requests = []
        pub.inviteEpoch = 0
        do {
            try await cloudStep(.publicSave) { try await writeInvite(s, pub: &pub) }
        } catch {
            if let oldSecret { try? keys.set(oldSecret, for: KeyAccount.invite(id)) }     // the old link keeps working
            throw error
        }
        let final = pub
        edit(id) { $0.pub = final }
        if let oldName { try? await store.delete(recordName: oldName) }
        try? await store.unsubscribe(tag: oldTag)
        if let oldRequestTag { try? await store.unsubscribe(tag: oldRequestTag, alert: .joinRequest) }
        try? await store.subscribe(tag: kj.requestTag, alert: .joinRequest)
        return try link(id)
    }
}
