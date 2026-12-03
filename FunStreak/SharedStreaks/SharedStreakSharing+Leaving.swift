import Foundation

/// A successor's new hub, announced in their own zone so the others can find it (plan §5.4, D3).
struct SharedHubAnnounce: Codable, Equatable { var streakID: String; var hubURL: String }
enum SharedAnnounce { static let kind = "sharedHubAnnounce"; static let name = "hub-announce" }

/// M4 (+ M4b fixes): leaving, removing, ending and owner hand-off for shared streaks. Personal habits and their history
/// are never touched; the others keep the shared history (their ledger and the owner's periods).
extension SharedStreakSharing {
    /// Leaves a shared streak. My zone (my results for it) is deleted, I leave the others' zones and the hub. An owner
    /// with others in hands over: the oldest remaining member rebuilds the hub. Offline, nothing happens and it throws,
    /// so the streak stays until the leave can really be done (review M4b #7). My own habit and its streak stay.
    func leave(_ id: UUID) async throws {
        if let c = streak(id)?.cloud { try await leaveCloud(c, deleteHub: c.isOwner) }
        store.update { $0.sharedStreaks.removeAll { $0.id == id } }
    }

    /// The cloud side of leaving. It first checks iCloud can be reached (a transient error throws and changes nothing).
    func leaveCloud(_ c: SharedCloud, deleteHub: Bool) async throws {
        try await backend.sync()
        try? await backend.deleteZone(c.myZone)
        for z in c.inboxes { try? await backend.deleteZone(z) }
        if let inbox = c.inbox { try? await backend.leave(zone: inbox) }
        for z in c.acceptedZones { try? await backend.leave(zone: z) }
        if deleteHub { try? await backend.deleteZone(c.hubZone) } else { try? await backend.leave(zone: c.hubZone) }
    }

    /// Owner only: takes a person out. They lose the hub at once; each member's phone then removes them from its zone.
    func remove(_ id: UUID, user: UserID) async throws {
        guard let s = streak(id), let c = s.cloud, c.isOwner, !s.isReadOnlyHere else { throw SharingError.notOwner }
        guard user != c.myUserID, var e = c.roster.first(where: { $0.userID == user }) else { throw SharingError.notAMember }
        e.state = .removed
        e.leftDay = today
        try await backend.save([RecordDraft(zone: c.hubZone, name: Names.roster(user), kind: Kind.roster, payload: SharedCodec.encode(e))])
        try await backend.removeParticipant(user, from: c.hubZone)
        let updated = c.roster.map { $0.userID == user ? e : $0 }
        edit(id) { $0.cloud?.roster = updated }
        try await reconcile(id)
    }

    /// Owner only: ends it for everyone. The final periods go out first, then the goal gets an end day. Every phone
    /// keeps a read-only copy and leaves iCloud; the owner's hub goes once all members have left (review M4b #10).
    func end(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud, c.isOwner, !s.isReadOnlyHere else { throw SharingError.notOwner }
        try await publishPeriods(id)
        edit(id) { $0.endedDay = self.today }
        try await backend.save([RecordDraft(zone: c.hubZone, name: SharedNames.goal, kind: SharedKind.goal,
                                            payload: SharedCodec.encode(SharedRecordRules.payload(streak(id)!, owner: c.myUserID)))])
        for z in c.inboxes { try? await backend.deleteZone(z) }
        edit(id) { $0.cloud?.inboxes = [] }
        try await backend.sync()
    }

    /// A member sees the end (after importing the final data): leave iCloud, keep the read-only copy.
    func ended(_ id: UUID) async {
        guard let c = streak(id)?.cloud else { return }
        try? await leaveCloud(c, deleteHub: false)
        edit(id) { $0.cloud = nil }
    }

    /// I was removed (or my leave was recorded): leave iCloud and keep a read-only copy marked as ended.
    func finishRemoved(_ id: UUID) async {
        guard let c = streak(id)?.cloud else { return }
        try? await leaveCloud(c, deleteHub: false)
        edit(id) { st in
            st.endedDay = st.endedDay ?? self.today
            st.cloud = nil
            if let i = st.members.lastIndex(where: { $0.memberID == AppData.meID && $0.leftDay == nil }) { st.members[i].leftDay = self.today }
        }
    }

    /// An ended (read-only) streak, removed from this phone. If I still own something of it in iCloud, that goes too.
    func forget(_ id: UUID) async {
        if let c = streak(id)?.cloud { try? await leaveCloud(c, deleteHub: c.isOwner) }
        store.update { $0.sharedStreaks.removeAll { $0.id == id } }
    }

    // MARK: Hand-off when the hub is gone

    /// The hub has been gone for at least an hour. If the owner's own zone is still there, I was removed: finish. Else
    /// the successor (oldest remaining member) rebuilds it, and the others adopt the successor's announced hub. With
    /// nobody to take over, or no new hub after 30 days, it ends (review M4b #2, #11, #19, #20).
    func handleHubGone(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud else { return }
        let since = c.hubMissingSince ?? now()
        if c.hubMissingSince == nil { edit(id) { $0.cloud?.hubMissingSince = since } }
        guard now().timeIntervalSince(since) >= Self.missingGrace else { return }
        let visible = Set(await backend.visibleZones())
        if visible.contains(memberZone(id, c.ownerUserID)) { await finishRemoved(id); return }       // the owner is still here
        // The owner's own zone still exists (its share link still resolves) even though I cannot see it: I was removed.
        // An owner who left deleted it, so the link no longer resolves (UNVERIFIED U47 on CloudKit).
        if let ownerURL = c.roster.first(where: { $0.userID == c.ownerUserID }).flatMap({ URL(string: $0.shareURL) }) {
            do {
                _ = try await backend.peekShare(ownerURL)
                await finishRemoved(id)
                return
            } catch BackendError.invalidShareURL {
                // gone: the owner left; hand over below
            } catch {
                return                                                  // offline or unclear: decide later
            }
        }
        if let mine = c.roster.first(where: { $0.userID == c.myUserID }), mine.state != .approved { await finishRemoved(id); return }
        // Everyone else removed me from their zones too: I was removed, not handed the streak. (An owner who leaves
        // deletes only their own zone; the other members' zones stay reachable.)
        let others = c.roster.filter { $0.state == .approved && $0.userID != c.myUserID && $0.userID != c.ownerUserID }
        if !others.isEmpty && !others.contains(where: { visible.contains(memberZone(id, $0.userID)) }) { await finishRemoved(id); return }
        // shortcut: with only the owner and me, an owner removal and an owner leave look the same from here; I then keep
        // a solo copy that waits for others and touches nobody. Upgrade with a removal notice the owner leaves first.
        let successor = OwnerSuccession.next(roster: c.roster, excluding: [c.ownerUserID])
        guard let successor, now().timeIntervalSince(since) < Self.abandonAfter else { await finishRemoved(id); return }
        if successor == c.myUserID {
            guard !s.isReadOnlyHere else { return }                     // never rewrite a newer goal with an older build
            try await rebuildHub(id)
            return
        }
        // Adopt only the successor's own announced hub (a deterministic choice every phone makes the same way).
        let zone = memberZone(id, successor)
        guard visible.contains(zone) else { return }
        for rec in await backend.records(in: zone) where rec.kind == SharedAnnounce.kind && rec.creator == successor && rec.lastModifiedBy == successor {
            guard let a: SharedHubAnnounce = SharedCodec.decode(rec.payload), a.streakID == id.uuidString, let url = URL(string: a.hubURL) else { continue }
            let expected = ZoneRef(name: SharedZones.hub(id), owner: successor)
            if let peeked = try? await backend.peekShare(url), peeked != expected { continue }
            do {
                let hub = try await backend.acceptShare(url)
                guard hub == expected else { try? await backend.leave(zone: hub); continue }
                edit(id) { st in
                    st.cloud?.hubZone = hub
                    st.cloud?.ownerUserID = successor
                    st.cloud?.hubShareURL = nil
                    st.cloud?.hubMissingSince = nil
                }
                try await backend.sync()
                try await reconcile(id)
                return
            } catch BackendError.notInvited { continue }
        }
    }

    /// I am the successor: a new hub with the same goal, creator and history, the previous owner marked left, the others
    /// added. Pending invitees are not carried over (their inboxes were the old owner's): the new owner invites again.
    func rebuildHub(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud else { return }
        let me = c.myUserID
        let hub = try await backend.ensureZone(SharedZones.hub(id))
        let url = try await shareURL(hub, title: s.goal.name)
        var roster = c.roster.filter { $0.state == .approved || $0.state == .left || $0.state == .removed }
        for i in roster.indices where roster[i].userID == c.ownerUserID && roster[i].state == .approved {
            roster[i].state = .left
            roster[i].leftDay = today
        }
        var drafts = [RecordDraft(zone: hub, name: SharedNames.goal, kind: SharedKind.goal,
                                  payload: SharedCodec.encode(SharedRecordRules.payload(s, owner: me))),
                      RecordDraft(zone: hub, name: SharedNames.periods, kind: SharedKind.periods,
                                  payload: SharedCodec.encode(SharedRecordRules.payload(runs: SharedStreakRules().effectiveLedger(s), streakID: id)))]
        drafts += roster.map { RecordDraft(zone: hub, name: Names.roster($0.userID), kind: Kind.roster, payload: SharedCodec.encode($0)) }
        try await backend.save(drafts)
        for e in roster where e.state == .approved && e.userID != me {
            try await backend.addParticipant(e.userID, to: hub, permission: .readOnly)
        }
        try await backend.save([RecordDraft(zone: c.myZone, name: SharedAnnounce.name, kind: SharedAnnounce.kind,
                                            payload: SharedCodec.encode(SharedHubAnnounce(streakID: id.uuidString, hubURL: url.absoluteString)))])
        edit(id) { st in
            st.cloud?.hubZone = hub
            st.cloud?.ownerUserID = me
            st.cloud?.hubShareURL = url.absoluteString
            st.cloud?.roster = roster
            st.cloud?.hubMissingSince = nil
            st.ledger = SharedStreakRules().effectiveLedger(s)
            st.ownerLedger = nil
        }
    }
}
