import Foundation

/// A successor's new hub, announced in their own zone so the others can find it (plan §5.4, D3).
struct SharedHubAnnounce: Codable, Equatable { var streakID: String; var hubURL: String }
enum SharedAnnounce { static let kind = "sharedHubAnnounce"; static let name = "hub-announce" }

/// M4: leaving, removing, ending and owner hand-off for shared streaks. Personal habits and their history are never
/// touched; the others keep the shared history (their ledger and the owner's periods).
extension SharedStreakSharing {
    /// Leaves a shared streak. My zone (my results for it) is deleted, I leave the others' zones and the hub. An owner
    /// with others in hands over: the oldest remaining member rebuilds the hub. The streak is then gone from this phone;
    /// my own habit and its streak stay.
    func leave(_ id: UUID) async throws {
        if let c = streak(id)?.cloud { await leaveCloud(c, deleteHub: c.isOwner) }
        store.update { $0.sharedStreaks.removeAll { $0.id == id } }
    }

    func leaveCloud(_ c: SharedCloud, deleteHub: Bool) async {
        try? await backend.deleteZone(c.myZone)
        for z in c.inboxes { try? await backend.deleteZone(z) }
        if let inbox = c.inbox { try? await backend.leave(zone: inbox) }
        for z in c.acceptedZones { try? await backend.leave(zone: z) }
        if deleteHub { try? await backend.deleteZone(c.hubZone) } else { try? await backend.leave(zone: c.hubZone) }
    }

    /// Owner only: takes a person out. They lose the hub at once; each member's phone then removes them from its zone.
    func remove(_ id: UUID, user: UserID) async throws {
        guard let c = streak(id)?.cloud, c.isOwner else { throw SharingError.notOwner }
        guard user != c.myUserID, var e = c.roster.first(where: { $0.userID == user }) else { throw SharingError.notAMember }
        e.state = .removed
        e.leftDay = today
        try await backend.save([RecordDraft(zone: c.hubZone, name: Names.roster(user), kind: Kind.roster, payload: SharedCodec.encode(e))])
        try await backend.removeParticipant(user, from: c.hubZone)
        let updated = c.roster.map { $0.userID == user ? e : $0 }
        edit(id) { $0.cloud?.roster = updated }
        try await reconcile(id)
    }

    /// Owner only: ends it for everyone. The goal gets an end day; every phone keeps a read-only copy and leaves iCloud.
    func end(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud, c.isOwner else { throw SharingError.notOwner }
        edit(id) { $0.endedDay = self.today }
        try await backend.save([RecordDraft(zone: c.hubZone, name: SharedNames.goal, kind: SharedKind.goal,
                                            payload: SharedCodec.encode(SharedRecordRules.payload(streak(id)!, owner: c.myUserID)))])
        for z in c.inboxes { try? await backend.deleteZone(z) }
        try await backend.sync()
    }

    /// A member sees the end: leave iCloud, keep the read-only copy.
    func ended(_ id: UUID) async {
        guard let c = streak(id)?.cloud else { return }
        await leaveCloud(c, deleteHub: false)
        edit(id) { $0.cloud = nil }
    }

    /// An ended (read-only) streak, removed from this phone. If I still own something of it in iCloud, that goes too.
    func forget(_ id: UUID) async {
        if let c = streak(id)?.cloud { await leaveCloud(c, deleteHub: c.isOwner) }
        store.update { $0.sharedStreaks.removeAll { $0.id == id } }
    }

    // MARK: Hand-off when the hub is gone

    /// The hub vanished on two syncs in a row: the successor (oldest remaining member) rebuilds it from their copy, the
    /// others adopt the successor's announced hub. One stale sync never acts (D11).
    func handleHubGone(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud else { return }
        let streakCount = c.hubMissingStreak + 1
        edit(id) { $0.cloud?.hubMissingStreak = streakCount }
        guard streakCount >= 2 else { return }
        let visible = Set(await backend.visibleZones())
        let successor = OwnerSuccession.next(roster: c.roster, excluding: [c.ownerUserID])
        guard let successor else { edit(id) { $0.endedDay = self.today; $0.cloud = nil }; return }   // nobody left
        if successor == c.myUserID { try await rebuildHub(id); return }
        let zone = memberZone(id, successor)
        guard visible.contains(zone) else { return }
        for rec in await backend.records(in: zone) where rec.kind == SharedAnnounce.kind && rec.creator == successor && rec.lastModifiedBy == successor {
            guard let a: SharedHubAnnounce = SharedCodec.decode(rec.payload), a.streakID == id.uuidString, let url = URL(string: a.hubURL) else { continue }
            if let peeked = try? await backend.peekShare(url), peeked != ZoneRef(name: SharedZones.hub(id), owner: successor) { continue }
            do {
                let hub = try await backend.acceptShare(url)
                guard hub == ZoneRef(name: SharedZones.hub(id), owner: successor) else { try? await backend.leave(zone: hub); continue }
                edit(id) { st in
                    st.cloud?.hubZone = hub
                    st.cloud?.ownerUserID = successor
                    st.cloud?.hubShareURL = nil
                    st.cloud?.hubMissingStreak = 0
                }
                try await backend.sync()
                try await reconcile(id)
                return
            } catch BackendError.notInvited { continue }
        }
    }

    /// I am the successor: a new hub with the same goal and history, the previous owner marked left, the others added.
    func rebuildHub(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud else { return }
        let me = c.myUserID
        let hub = try await backend.ensureZone(SharedZones.hub(id))
        let url: URL
        if let existing = await backend.shareURL(for: hub) { url = existing }
        else { url = try await backend.createShare(zone: hub, publicPermission: .none, title: s.goal.name) }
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
            st.cloud?.hubMissingStreak = 0
            st.ledger = SharedStreakRules().effectiveLedger(s)
            st.ownerLedger = nil
        }
    }
}
