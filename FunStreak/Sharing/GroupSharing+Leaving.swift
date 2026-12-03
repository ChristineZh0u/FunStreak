import Foundation

/// M5: leaving, removing, hand-off, ending a group and deleting all shared data (plan D3, D4, review points 9, 17, 20).
extension GroupSharing {
    // MARK: Leaving

    /// Leaves a group. My zone is deleted, so my results and habits disappear for everyone (plan D4). The group keeps only the
    /// anonymous flame ledger that the other members already hold. An owner who leaves hands the group over (D3): nothing is
    /// announced, the oldest remaining member notices the hub is gone and rebuilds it from their copy of the roster.
    func leaveGroup(_ id: UUID) async throws {
        guard let r = remote(of: id) else { removeLocal(id); return }
        await leaveCloud(r, deleteHub: r.role == .owner)
        removeLocal(id)
    }

    /// Deletes a group nobody else is in. As the owner, first cancels invitations still pending (removes those people
    /// from the hub share), then leaves the way an owner does: the hub, inboxes and my zone are deleted. Then it is
    /// gone from this phone.
    func deleteGroup(_ id: UUID) async throws {
        guard let r = remote(of: id) else { removeLocal(id); return }
        if r.role == .owner, let hub = r.hubZone, let people = try? await backend.participants(of: hub) {
            for p in people where p.userID != r.myUserID { try? await backend.removeParticipant(p.userID, from: hub) }
        }
        try await leaveGroup(id)
    }

    /// The cloud side of leaving. Errors are ignored on purpose: a half-finished leave must not trap the person in the group
    /// (UNVERIFIED(U9): how a participant leaves).
    func leaveCloud(_ r: RemoteGroup, deleteHub: Bool) async {
        try? await backend.deleteZone(r.myZone)
        for inbox in r.inboxes ?? [] { try? await backend.deleteZone(inbox) }     // owner: invitees' inboxes
        if let inbox = r.inbox { try? await backend.leave(zone: inbox) }         // invitee: my inbox at the owner
        for door in r.doorZones { try? await backend.deleteZone(door) }          // legacy public doors (before §19)
        if let door = r.doorZone { try? await backend.leave(zone: door) }
        for z in r.acceptedZones { try? await backend.leave(zone: z) }
        if let hub = r.hubZone {
            if deleteHub { try? await backend.deleteZone(hub) } else { try? await backend.leave(zone: hub) }
        }
    }

    /// Removes the group from this phone, with other people's data that nothing else uses. My own results stay (they are my habits).
    func removeLocal(_ id: UUID) {
        store.update { d in
            guard let i = d.groups.firstIndex(where: { $0.id == id }) else { return }
            let others = Set(d.groups[i].members.map(\.memberID)).subtracting([AppData.meID])
            d.groups.remove(at: i)
            let stillUsed = Set(d.groups.flatMap { $0.members.map(\.memberID) })
            d.results.removeAll { others.contains($0.memberID) && !stillUsed.contains($0.memberID) }
        }
    }

    /// Forgets a group that ended, or that I was removed from. If I own what is left of it, that is deleted too.
    func forgetGroup(_ id: UUID) async {
        if let r = remote(of: id) { await leaveCloud(r, deleteHub: r.role == .owner) }
        removeLocal(id)
    }

    // MARK: Removing someone

    /// Owner only. The person loses the hub at once; each member's phone then removes them from its own zone and writes a receipt.
    func removeMember(_ id: UUID, user: UserID) async throws {
        guard let r = remote(of: id), r.role == .owner, let hub = r.hubZone else { throw SharingError.notOwner }
        guard user != r.myUserID, var entry = r.roster.first(where: { $0.userID == user }) else { throw SharingError.notAMember }
        entry.state = .removed
        entry.leftDay = day(in: entry.timeZoneID)
        try await backend.save([RecordDraft(zone: hub, name: Names.roster(user), kind: Kind.roster, payload: SharedCodec.encode(entry))])
        try await backend.removeParticipant(user, from: hub)
        let inbox = ZoneRef(name: GroupZones.inbox(id, user: user), owner: r.myUserID)
        if (r.inboxes ?? []).contains(inbox) { try? await backend.deleteZone(inbox) }
        editRemote(id) { rr in
            rr.roster = rr.roster.map { $0.userID == user ? entry : $0 }
            rr.inboxes?.removeAll { $0 == inbox }
        }
        try await reconcileGroup(id)      // removes them from my own zone and writes my receipt
    }

    /// True while a removed person may still be able to read some member's zone (UNVERIFIED(U7): how long removal takes).
    func removalPending(_ id: UUID, user: UserID) async -> Bool {
        guard let r = remote(of: id), r.roster.contains(where: { $0.userID == user && $0.state == .removed }) else { return false }
        let visible = Set(await backend.visibleZones())
        for e in r.roster where e.state == .approved && e.userID != user {
            let zone = memberZone(id, e.userID)
            guard visible.contains(zone) else { continue }          // a member I cannot reach has gone; nothing to wait for
            let acked = await backend.records(in: zone).contains { $0.name == Names.removalAck(user) && $0.creator == e.userID }
            if !acked { return true }
        }
        return false
    }

    // MARK: Ending a group

    /// Owner only. Writes an "end" marker into the hub. Every member's phone then leaves and keeps the group read-only.
    /// shortcut: a phone that stays offline until the owner has forgotten the group sees only a missing hub and may rebuild it;
    /// upgrade by keeping the ended hub for a few weeks before `forgetGroup`.
    func endGroup(_ id: UUID) async throws {
        guard let r = remote(of: id), r.role == .owner, let hub = r.hubZone else { throw SharingError.notOwner }
        try await backend.save([RecordDraft(zone: hub, name: Names.end, kind: Kind.end, payload: SharedCodec.encode(EndPayload(at: now())))])
        for z in r.doorZones + (r.inboxes ?? []) { try? await backend.deleteZone(z) }
        editRemote(id) { $0.endedReason = .ended; $0.doorZones = []; $0.inboxes = [] }
    }

    /// A member sees the end marker: leave the cloud, keep the group on the phone as it was.
    func groupEnded(_ id: UUID) async throws {
        guard let r = remote(of: id) else { return }
        await leaveCloud(r, deleteHub: false)
        editRemote(id) { $0.endedReason = .ended }
    }

    // MARK: Deleting everything

    /// Leaves every group (an owner with other members hands over) and deletes whatever is left in my own iCloud database
    /// for this app. Copies other members already cached on their phones can stay until their phones sync (review point 28).
    func deleteAllSharedData() async throws {
        let me = try await backend.currentUser()
        for g in store.snapshot.groups where g.remote != nil {
            if g.remote?.endedReason != nil { await forgetGroup(g.id) } else { try await leaveGroup(g.id) }
        }
        // Delete every zone I own, not only the ones this phone happens to have cached. On a new phone or after a cache
        // loss the private database can still hold zones (review point 34). Then leave the shares I still see.
        let owned = (try? await backend.ownedZones()) ?? []
        for z in owned { try? await backend.deleteZone(z) }
        for z in await backend.visibleZones() {
            if z.owner == me { try? await backend.deleteZone(z) } else { try? await backend.leave(zone: z) }
        }
    }

    // MARK: When the hub is gone

    /// The hub is not visible any more. Three possibilities (plan D3): someone already rebuilt it, the owner left and I should
    /// rebuild it, or I was removed or the group is over.
    func handleHubGone(_ id: UUID) async throws {
        guard let r = remote(of: id), let oldHub = r.hubZone else { return }
        let me = r.myUserID
        let visible = Set(await backend.visibleZones())
        let approved = r.roster.filter { $0.state == .approved }

        // 0. The hub is my OWN zone and it vanished (the user cleared app data in iCloud, `.purged`/`.encryptedDataReset`,
        // review point 15). My local file is the source of truth, so re-create the hub and re-publish from it.
        if r.role == .owner && oldHub.owner == me {
            try await rebuildHub(id)
            return
        }

        // The one member everyone agrees should take over: the oldest remaining, excluding the old owner and any member
        // whose zone this phone cannot reach. Only an announce from that member is accepted (review point 8).
        let unreachable = Set(approved.filter { $0.userID != me && !visible.contains(memberZone(id, $0.userID)) }.map(\.userID))
        let successor = OwnerSuccession.next(roster: r.roster, excluding: unreachable.union([oldHub.owner]))

        // 1. The successor announced a new hub in their own zone. Peek before accepting, so a forged link brings in nothing.
        if let successor, successor != me, visible.contains(memberZone(id, successor)) {
            for rec in await backend.records(in: memberZone(id, successor)) where rec.kind == Kind.hubAnnounce && rec.lastModifiedBy == successor {
                guard let a: HubAnnounce = SharedCodec.decode(rec.payload), a.groupID == id.uuidString,
                      let url = URL(string: a.hubURL) else { continue }
                if let peeked = try? await backend.peekShare(url), peeked.owner != successor { continue }   // review point 10
                do {
                    let hub = try await backend.acceptShare(url)
                    guard hub.owner == successor, hub != oldHub else { try? await backend.leave(zone: hub); continue }
                    editRemote(id) { $0.hubZone = hub; $0.ownerUserID = successor; $0.hubShareURL = nil; $0.hubMissingStreak = 0 }
                    try await backend.sync()
                    try await reconcileMember(id)
                    return
                } catch BackendError.notInvited { continue }      // their phone has not added me yet
            }
        }

        // 2. Other members exist but none of their zones is reachable: I was most likely removed (or they all left).
        // Do NOT delete my own zone on this guess (review point 4); just leave the shares I hold and mark the group removed.
        // If I am wrong, my zone survives and I can be re-let in.
        let others = approved.filter { $0.userID != me && $0.userID != oldHub.owner }
        let reachable = others.filter { visible.contains(memberZone(id, $0.userID)) }
        if reachable.isEmpty && !others.isEmpty && r.role != .owner {
            for z in r.acceptedZones { try? await backend.leave(zone: z) }
            editRemote(id) { $0.endedReason = .removed; $0.acceptedZones = [] }
            return
        }

        // 3. The owner's own zone is still there: the hub is gone for another reason (for example I was just removed). Wait.
        if visible.contains(memberZone(id, oldHub.owner)) { return }

        // 4. The owner left and I am the successor: rebuild the hub from my copy of the roster.
        if successor == me { try await rebuildHub(id) }
    }

    /// The new owner builds a new hub from the cached roster and announces it in their own zone. The flame survives because every
    /// member already holds the ledger (review point 20).
    func rebuildHub(_ id: UUID) async throws {
        guard let g = group(id), let r = g.remote, let oldHub = r.hubZone else { return }
        let me = r.myUserID
        // Last check before building: if a better-ranked member already announced a reachable hub, adopt theirs instead,
        // so two phones that both thought they were the successor do not split the group (review point 17).
        let visible = Set(await backend.visibleZones())
        let betterRanked = r.roster
            .filter { $0.state == .approved && $0.userID != me && $0.userID != oldHub.owner && visible.contains(memberZone(id, $0.userID)) }
            .filter { ($0.joinedAt, $0.userID) < ((r.roster.first { $0.userID == me }?.joinedAt ?? g.createdAt), me) }
        for e in betterRanked.sorted(by: { ($0.joinedAt, $0.userID) < ($1.joinedAt, $1.userID) }) {
            for rec in await backend.records(in: memberZone(id, e.userID)) where rec.kind == Kind.hubAnnounce && rec.lastModifiedBy == e.userID {
                if let a: HubAnnounce = SharedCodec.decode(rec.payload), a.groupID == id.uuidString, let url = URL(string: a.hubURL),
                   (try? await backend.peekShare(url))?.owner == e.userID, let hub = try? await backend.acceptShare(url), hub.owner == e.userID {
                    editRemote(id) { $0.hubZone = hub; $0.ownerUserID = e.userID; $0.hubShareURL = nil; $0.hubMissingStreak = 0 }
                    try await backend.sync()
                    try await reconcileMember(id)
                    return
                }
            }
        }
        let hub = try await backend.ensureZone(GroupZones.hub(id))
        let url = try await backend.createShare(zone: hub, publicPermission: .none, title: g.name)
        var roster: [RosterEntry] = []
        for var e in r.roster {
            switch e.state {
            case .pending, .declined: continue                 // their inbox was the old owner's: the new owner invites them again
            case .approved where e.userID == oldHub.owner && oldHub.owner != me:
                e.state = .left                                 // the previous owner left; but not when I am re-creating my own hub
                e.leftDay = today
            default: break
            }
            roster.append(e)
        }
        let info = GroupInfo(groupID: id.uuidString, name: g.name, emoji: g.emoji, createdAt: g.createdAt,
                             createdDay: g.createdDay, goal: g.suggestedGoal, ownerUserID: me)
        var drafts = [RecordDraft(zone: hub, name: Names.group, kind: Kind.group, payload: SharedCodec.encode(info))]
        drafts += roster.map { RecordDraft(zone: hub, name: Names.roster($0.userID), kind: Kind.roster, payload: SharedCodec.encode($0)) }
        try await backend.save(drafts)
        for e in roster where e.state == .approved && e.userID != me {
            try await backend.addParticipant(e.userID, to: hub, permission: .readOnly)
        }
        try await backend.save([RecordDraft(zone: r.myZone, name: Names.hubAnnounce, kind: Kind.hubAnnounce,
                                            payload: SharedCodec.encode(HubAnnounce(groupID: id.uuidString, hubURL: url.absoluteString)))])
        editGroup(id) { g in
            g.remote?.role = .owner
            g.remote?.ownerUserID = me
            g.remote?.hubZone = hub
            g.remote?.hubShareURL = url.absoluteString
            g.remote?.doorZones = []
            g.remote?.inboxes = []
            g.remote?.roster = roster
        }
    }
}
