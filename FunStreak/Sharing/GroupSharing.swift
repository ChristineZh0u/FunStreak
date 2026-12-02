import Foundation

/// Where this phone keeps its own data. `AppModel` is the real store; tests use a plain box.
protocol LocalStore: AnyObject {
    /// A copy of the data, safe to read from any thread.
    var snapshot: AppData { get }
    func update(_ change: (inout AppData) -> Void)
}

enum SharingError: Error, Equatable {
    case notShared
    case notOwner
    case notAMember
    case noDoorInfo
    case alreadyInGroup
}

/// Group sharing on top of `SharingBackend` (docs/SHARING_PLAN.md §3.4). It never talks to CloudKit directly.
///
/// How people find each other (plan v2, with one change found while building, see the plan's section 3.4):
/// - the OWNER holds the *hub* (group info and the roster, read-only for everyone else) and any number of *doors*
///   (a link anyone can use to send a join request);
/// - every member holds one *member zone* (their card, linked habits, results, votes), shared read-only with the others;
/// - a joiner sends a request through a door, an approved member writes a vote in their own zone, the owner's phone
///   reads the votes and lets the person in, and every member's phone then adds that person to its own zone.
/// Every step is an idempotent `reconcile()`, so a phone that is offline or closed just catches up later.
final class GroupSharing {
    let backend: SharingBackend
    let store: LocalStore
    var now: () -> Date
    var timeZone: TimeZone
    var displayName: () -> String

    init(backend: SharingBackend, store: LocalStore, now: @escaping () -> Date = Date.init,
         timeZone: TimeZone = .current, displayName: @escaping () -> String = { "Me" }) {
        self.backend = backend
        self.store = store
        self.now = now
        self.timeZone = timeZone
        self.displayName = displayName
    }

    // MARK: Local helpers

    func group(_ id: UUID) -> FriendGroup? { store.snapshot.groups.first { $0.id == id } }

    func remote(of id: UUID) -> RemoteGroup? { group(id)?.remote }

    func editGroup(_ id: UUID, _ change: (inout FriendGroup) -> Void) {
        store.update { d in if let i = d.groups.firstIndex(where: { $0.id == id }) { change(&d.groups[i]) } }
    }

    func editRemote(_ id: UUID, _ change: (inout RemoteGroup) -> Void) {
        editGroup(id) { g in if var r = g.remote { change(&r); g.remote = r } }
    }

    var today: LocalDay { LocalDay(now(), in: timeZone) }

    func day(in tzID: String) -> LocalDay { LocalDay(now(), in: TimeZone(identifier: tzID) ?? timeZone) }

    // MARK: Creating and inviting

    /// Turns a local group into a shared one. Pretend people and their pretend results are dropped (plan §6).
    func shareGroup(_ id: UUID) async throws {
        guard let g = group(id), g.remote == nil else { return }
        let me = try await backend.currentUser()
        let hub = try await backend.ensureZone(GroupZones.hub(id))
        let mine = try await backend.ensureZone(GroupZones.member(id, user: me))
        let hubURL = try await backend.createShare(zone: hub, publicPermission: .none, title: g.name)
        let myURL = try await backend.createShare(zone: mine, publicPermission: .none, title: g.name)
        let entry = RosterEntry(userID: me, name: displayName(), shareURL: myURL.absoluteString, state: .approved,
                                joinedAt: g.createdAt, joinDay: g.createdDay, timeZoneID: timeZone.identifier)
        store.update { d in
            guard let i = d.groups.firstIndex(where: { $0.id == id }) else { return }
            let demoIDs = Set(d.groups[i].members.filter { $0.isDemo }.map(\.memberID))
            d.groups[i].members.removeAll { $0.isDemo }
            d.groups[i].links.removeAll { demoIDs.contains($0.memberID) }
            // Demo people's results are only dropped when no other group uses them.
            let stillUsed = Set(d.groups.enumerated().filter { $0.offset != i }.flatMap { $0.element.members.map(\.memberID) })
            d.results.removeAll { demoIDs.contains($0.memberID) && !stillUsed.contains($0.memberID) }
            if let m = d.groups[i].members.firstIndex(where: \.isMe) { d.groups[i].members[m].userID = me }
            d.groups[i].isDemo = false
            d.groups[i].remote = RemoteGroup(myUserID: me, ownerUserID: me, role: .owner, hubZone: hub, hubShareURL: hubURL.absoluteString,
                                             myZone: mine, myShareURL: myURL.absoluteString, roster: [entry])
        }
        let info = GroupInfo(groupID: id.uuidString, name: g.name, emoji: g.emoji, createdAt: g.createdAt,
                             createdDay: g.createdDay, goal: g.suggestedGoal, ownerUserID: me)
        try await backend.save([
            RecordDraft(zone: hub, name: Names.group, kind: Kind.group, payload: SharedCodec.encode(info)),
            RecordDraft(zone: hub, name: Names.roster(me), kind: Kind.roster, payload: SharedCodec.encode(entry)),
        ])
        try await publishMine(id)
    }

    /// Opens a new door and returns its link. The door closes itself after the first person asks to join (plan D2).
    func inviteLink(_ id: UUID) async throws -> URL {
        guard let g = group(id), let r = g.remote else { throw SharingError.notShared }
        guard r.role == .owner else { throw SharingError.notOwner }
        let token = String(UUID().uuidString.prefix(8)).lowercased()
        let door = try await backend.ensureZone(GroupZones.door(id, token: token))
        let url = try await backend.createShare(zone: door, publicPermission: .readWrite, title: g.name)
        let info = DoorInfo(groupID: id.uuidString, name: g.name, emoji: g.emoji,
                            memberCount: r.roster.filter { $0.state == .approved }.count)
        try await backend.save([RecordDraft(zone: door, name: Names.doorInfo, kind: Kind.doorInfo, payload: SharedCodec.encode(info))])
        editRemote(id) { $0.doorZones.append(door) }
        return url
    }

    // MARK: Joining

    /// Opens a door link and asks to join. The person sees only the group's name and size until someone lets them in.
    @discardableResult
    func join(_ url: URL) async throws -> UUID {
        let me = try await backend.currentUser()
        let door = try await backend.acceptShare(url)
        var info = await doorInfo(door)
        if info == nil { try await backend.sync(); info = await doorInfo(door) }   // UNVERIFIED(U12): records can arrive a moment after accept
        guard let info, let gid = UUID(uuidString: info.groupID) else { throw SharingError.noDoorInfo }
        if group(gid) != nil { throw SharingError.alreadyInGroup }
        let mine = try await backend.ensureZone(GroupZones.member(gid, user: me))
        let myURL = try await backend.createShare(zone: mine, publicPermission: .none, title: info.name)
        let request = JoinRequest(userID: me, name: displayName(), shareURL: myURL.absoluteString, timeZoneID: timeZone.identifier)
        try await backend.save([RecordDraft(zone: door, name: Names.request(me), kind: Kind.joinRequest, payload: SharedCodec.encode(request))])
        let stamp = now()
        let membership = Membership(memberID: AppData.meID, name: AppData.me.name, joinedAt: stamp, joinDay: today, state: .pending,
                                    userID: me, timeZoneID: timeZone.identifier)
        let g = FriendGroup(id: gid, name: Limits.clean(info.name, max: 40), emoji: Limits.emoji(info.emoji, fallback: "👨‍👩‍👧"),
                            createdAt: stamp, createdDay: today,
                            members: [membership],
                            remote: RemoteGroup(myUserID: me, ownerUserID: door.owner, role: .joiner, joinState: .requested,
                                                myZone: mine, myShareURL: myURL.absoluteString, doorZone: door))
        store.update { $0.groups.append(g) }
        return gid
    }

    private func doorInfo(_ door: ZoneRef) async -> DoorInfo? {
        await backend.records(in: door).first { $0.name == Names.doorInfo && $0.lastModifiedBy == door.owner }
            .flatMap { SharedCodec.decode($0.payload) }
    }

    // MARK: Letting people in

    /// Allow: writes my vote into my own zone. The owner's phone acts on it at the next `reconcile()`.
    func approve(_ id: UUID, user: UserID) async throws { try await vote(id, user: user, allow: true) }

    func decline(_ id: UUID, user: UserID) async throws { try await vote(id, user: user, allow: false) }

    private func vote(_ id: UUID, user: UserID, allow: Bool) async throws {
        guard let r = remote(of: id), r.role != .joiner else { throw SharingError.notAMember }
        let v = Vote(userID: user, by: r.myUserID, at: now())
        let (kind, name) = allow ? (Kind.approval, Names.approval(user)) : (Kind.decline, Names.decline(user))
        try await backend.save([RecordDraft(zone: r.myZone, name: name, kind: kind, payload: SharedCodec.encode(v))])
    }

    // MARK: Reconcile

    /// Brings this phone up to date for every shared group: fetch, act on what others wrote, publish mine, import theirs.
    /// Returns the groups that failed, so one broken group does not stop the others.
    @discardableResult
    func reconcile() async throws -> [UUID: Error] {
        try await backend.sync()
        var failures: [UUID: Error] = [:]
        for g in store.snapshot.groups where g.remote != nil {
            do { try await reconcileGroup(g.id) } catch { failures[g.id] = error }
        }
        try? await backend.sync()
        return failures
    }

    func reconcileGroup(_ id: UUID) async throws {
        guard let r = remote(of: id), r.endedReason == nil else { return }
        if r.role == .joiner { try await reconcileJoiner(id) } else { try await reconcileMember(id) }
    }

    private func reconcileJoiner(_ id: UUID) async throws {
        guard let r = remote(of: id) else { return }
        // The hub URL may already be saved from a previous pass, even if the owner has since deleted the door.
        var hubURLText = r.hubShareURL
        if hubURLText == nil, let door = r.doorZone, Set(await backend.visibleZones()).contains(door) {
            // Only the owner's own answer counts: a joiner can write into the door too (review point 18).
            let records = await backend.records(in: door)
            if let rec = records.first(where: { $0.name == Names.decision(r.myUserID) && $0.lastModifiedBy == door.owner }),
               let decision: Decision = SharedCodec.decode(rec.payload) {
                if !decision.approved { editRemote(id) { $0.joinState = .declined }; return }
                hubURLText = decision.hubURL
                // Remember the answer, then leave the door so nobody keeps a way to write into the owner's zones.
                editRemote(id) { $0.hubShareURL = decision.hubURL }
                try? await backend.leave(zone: door)
                editRemote(id) { $0.doorZone = nil }
            }
        }
        guard let hubURLText, let url = URL(string: hubURLText) else { return }   // no answer yet
        // Check whose zone the link points to BEFORE accepting, so a forged link brings in nothing (review point 10).
        let peeked = try? await backend.peekShare(url)
        guard peeked == nil || peeked?.owner == r.ownerUserID else { throw BackendError.other("hub owner mismatch") }
        let hub = try await backend.acceptShare(url)
        guard hub.owner == r.ownerUserID else { try? await backend.leave(zone: hub); throw BackendError.other("hub owner mismatch") }
        editGroup(id) { g in
            g.remote?.role = .member
            g.remote?.joinState = .approved
            g.remote?.hubZone = hub
            if let m = g.members.firstIndex(where: \.isMe) {
                g.members[m].state = .approved
                g.members[m].joinedAt = now()
                g.members[m].joinDay = today
            }
        }
        try await backend.sync()
        try await reconcileMember(id)
    }

    func memberZone(_ id: UUID, _ user: UserID) -> ZoneRef { ZoneRef(name: GroupZones.member(id, user: user), owner: user) }

    func reconcileMember(_ id: UUID) async throws {
        guard let g = group(id), var r = g.remote, let hub = r.hubZone else { return }
        let me = r.myUserID
        let isOwner = r.role == .owner

        // 0. The hub is gone: someone rebuilt it, the owner left, or I was removed (plan D3). Act only when it is gone on
        // two syncs in a row, so a single stale fetch after a crash or a cache loss never destroys anyone (review point 4).
        let visibleNow = Set(await backend.visibleZones())
        if !visibleNow.contains(hub) {
            let streak = (remote(of: id)?.hubMissingStreak ?? 0) + 1
            editRemote(id) { $0.hubMissingStreak = streak }
            if streak >= 2 { try await handleHubGone(id) }
            return
        }
        editRemote(id) { $0.hubMissingStreak = 0 }

        // 1. The roster, as the owner wrote it. Only the owner's own writes count.
        let hubRecords = await backend.records(in: hub)
        if !isOwner && hubRecords.contains(where: { $0.kind == Kind.end && $0.lastModifiedBy == hub.owner }) {
            try await groupEnded(id)
            return
        }
        var roster: [UserID: RosterEntry] = [:]
        for rec in hubRecords where rec.kind == Kind.roster && rec.lastModifiedBy == hub.owner {
            if let e: RosterEntry = SharedCodec.decode(rec.payload) { roster[e.userID] = e }
        }
        var changed = Set<UserID>()

        // 1a. Finish an interrupted shareGroup: if my hub has no group record or no roster entry for me, write them from
        // the local state (review point 22). Otherwise my own phone would show an empty group forever.
        if isOwner {
            if !hubRecords.contains(where: { $0.name == Names.group && $0.lastModifiedBy == me }) {
                let info = GroupInfo(groupID: id.uuidString, name: g.name, emoji: g.emoji, createdAt: g.createdAt,
                                     createdDay: g.createdDay, goal: g.suggestedGoal, ownerUserID: me)
                try await backend.save([RecordDraft(zone: hub, name: Names.group, kind: Kind.group, payload: SharedCodec.encode(info))])
            }
            if roster[me] == nil {
                let entry = RosterEntry(userID: me, name: displayName(), shareURL: r.myShareURL, state: .approved,
                                        joinedAt: g.createdAt, joinDay: g.createdDay, timeZoneID: timeZone.identifier)
                roster[me] = entry
                changed.insert(me)
            }
        }

        // 1b. A member whose zone I had accepted and that has vanished has left. Only act when the zone was also missing
        // on the previous sync (review point 4), so one stale fetch does not mark a live member as gone.
        let missingNow = r.acceptedZones.filter { !visibleNow.contains($0) }
        let confirmedGone = missingNow.filter { r.zonesMissingOnce.contains($0) }
        if isOwner {
            for z in confirmedGone {
                if var e = roster[z.owner], e.state == .approved {
                    e.state = .left
                    e.leftDay = day(in: e.timeZoneID)
                    roster[z.owner] = e
                    changed.insert(z.owner)
                }
            }
        }
        r.acceptedZones.removeAll { confirmedGone.contains($0) }
        r.zonesMissingOnce = missingNow

        // 2. The owner reads its doors for new requests.
        if isOwner { try await collectRequests(id, r: r, roster: &roster, changed: &changed) }

        // 3. Accept the zones of approved members. A link that leads to a zone someone else owns is refused (review point 19).
        let accepted = Set(r.acceptedZones)
        let visible = visibleNow
        for e in roster.values where e.state == .approved && e.userID != me {
            let expected = memberZone(id, e.userID)
            if accepted.contains(expected) && visible.contains(expected) { continue }
            guard let url = URL(string: e.shareURL) else { continue }
            // Check whose zone the pointer leads to BEFORE accepting, so a forged pointer brings in nothing (review point 10).
            if let peeked = try? await backend.peekShare(url), peeked != expected { continue }
            do {
                let zone = try await backend.acceptShare(url)
                if zone == expected {
                    if !r.acceptedZones.contains(zone) { r.acceptedZones.append(zone) }
                } else {
                    try? await backend.leave(zone: zone)             // forged pointer: not that person's zone
                }
            } catch BackendError.notInvited {
                continue                                              // their phone has not added me yet: try again next time
            } catch BackendError.invalidShareURL { continue }
        }
        // A vanished accepted zone is NOT dropped here; step 1b removes it only after it is gone on two syncs (review point 4).

        // 4. Votes from approved members, checked against forgery.
        let approvedIDs = Set(roster.values.filter { $0.state == .approved }.map(\.userID))
        var ballots: [UserID: [JoinDecisionRules.Ballot]] = [:]
        for member in approvedIDs {
            for rec in await backend.records(in: memberZone(id, member)) where rec.kind == Kind.approval || rec.kind == Kind.decline {
                guard let v: Vote = SharedCodec.decode(rec.payload),
                      JoinDecisionRules.isValidVote(record: rec, vote: v, approved: approvedIDs) else { continue }
                ballots[v.userID, default: []].append(.init(by: member, at: v.at, allow: rec.kind == Kind.approval))
            }
        }

        // 4b. Ghost members: approved long ago but whose zone this phone has never been able to accept. After 14 days the
        // owner marks them left, so they stop holding a roster slot and showing in the UI (review point 18).
        if isOwner {
            for e in roster.values where e.state == .approved && e.userID != me && !accepted.contains(memberZone(id, e.userID)) {
                if e.joinDay.days(to: today) >= 14 {
                    var g = e; g.state = .left; g.leftDay = today
                    roster[e.userID] = g
                    changed.insert(e.userID)
                }
            }
        }

        // 5. The owner lets people in or turns them down.
        if isOwner {
            for var e in roster.values where e.state == .pending {
                guard let allow = JoinDecisionRules.decide(ballots[e.userID] ?? []) else { continue }
                e.state = allow ? .approved : .declined
                e.joinDay = day(in: e.timeZoneID)
                roster[e.userID] = e
                changed.insert(e.userID)
                if allow { try await backend.addParticipant(e.userID, to: hub, permission: .readOnly) }
                if let doorName = e.doorZone, let door = r.doorZones.first(where: { $0.name == doorName }) {
                    let d = Decision(userID: e.userID, approved: allow, hubURL: allow ? r.hubShareURL : nil)
                    try await backend.save([RecordDraft(zone: door, name: Names.decision(e.userID), kind: Kind.decision, payload: SharedCodec.encode(d))])
                }
            }
            let drafts = changed.compactMap { roster[$0] }.map {
                RecordDraft(zone: hub, name: Names.roster($0.userID), kind: Kind.roster, payload: SharedCodec.encode($0))
            }
            if !drafts.isEmpty { try await backend.save(drafts) }

            // Rewrite a decided person's Decision if it is missing from a door that still exists: a door vandal can delete
            // it, which would leave the joiner stuck (review points 6, 23). The joiner reads it, then the door is retired.
            for e in roster.values where (e.state == .approved || e.state == .declined) {
                guard let doorName = e.doorZone, let door = r.doorZones.first(where: { $0.name == doorName }) else { continue }
                let records = await backend.records(in: door)
                let present = records.contains { $0.name == Names.decision(e.userID) && $0.lastModifiedBy == me }
                if !present {
                    let d = Decision(userID: e.userID, approved: e.state == .approved, hubURL: e.state == .approved ? r.hubShareURL : nil)
                    try await backend.save([RecordDraft(zone: door, name: Names.decision(e.userID), kind: Kind.decision, payload: SharedCodec.encode(d))])
                }
            }
        }

        // 6. Every member adds the people who were let in to its own zone (idempotent, safe when several phones do it).
        // Legit = the person who started the group, or someone an approved member voted for.
        // Who should be a participant of my zone: the owner and everyone an approved member voted for. We keep a local
        // set of who we have added, so we only hit the network when it must change (review point 19).
        let wantParticipants = Set(roster.values
            .filter { $0.state == .approved && $0.userID != me && ($0.userID == hub.owner || JoinDecisionRules.decide(ballots[$0.userID] ?? []) == true) }
            .map(\.userID))
        let knownParticipants = Set(r.myParticipants)
        if wantParticipants != knownParticipants {
            // The set changed: reconcile it against the server once.
            let have = Set((try? await backend.participants(of: r.myZone).map(\.userID)) ?? Array(knownParticipants))
            for userID in wantParticipants.subtracting(have) {
                try await backend.addParticipant(userID, to: r.myZone, permission: .readOnly)
            }
            r.myParticipants = Array(wantParticipants.union(have))
        }

        // 6b. People who left or were removed lose access to my zone. For a removal I also write a receipt, so the owner can
        // show "removal pending" until every phone has acted (review point 17).
        let mine = Set(await backend.records(in: r.myZone).map(\.name))
        for e in roster.values where (e.state == .removed || e.state == .left) && e.userID != me {
            if r.myParticipants.contains(e.userID) {
                try await backend.removeParticipant(e.userID, from: r.myZone)
                r.myParticipants.removeAll { $0 == e.userID }
            }
            if e.state == .removed && !mine.contains(Names.removalAck(e.userID)) {
                try await backend.save([RecordDraft(zone: r.myZone, name: Names.removalAck(e.userID), kind: Kind.removalAck,
                                                    payload: SharedCodec.encode(RemovalAck(userID: e.userID)))])
            }
        }

        if isOwner { try await retireDecidedDoors(id, r: remote(of: id) ?? r, roster: roster) }

        store.update { d in
            guard let i = d.groups.firstIndex(where: { $0.id == id }) else { return }
            d.groups[i].remote?.acceptedZones = r.acceptedZones
            d.groups[i].remote?.zonesMissingOnce = r.zonesMissingOnce
            d.groups[i].remote?.myParticipants = r.myParticipants
            d.groups[i].remote?.roster = roster.values.sorted { ($0.joinedAt, $0.userID) < ($1.joinedAt, $1.userID) }
        }
        try await publishMine(id)
        await importRemote(id)
    }

    /// Owner: read every open door. A request counts only if the person it names really wrote it (review point 18).
    private func collectRequests(_ id: UUID, r: RemoteGroup, roster: inout [UserID: RosterEntry], changed: inout Set<UserID>) async throws {
        for door in r.doorZones {
            var firstJoin = false
            for rec in await backend.records(in: door) where rec.kind == Kind.joinRequest {
                guard let req: JoinRequest = SharedCodec.decode(rec.payload),
                      JoinDecisionRules.isGenuine(request: req, record: rec), req.userID != r.myUserID else { continue }
                if roster[req.userID] != nil { continue }
                roster[req.userID] = RosterEntry(userID: req.userID, name: req.name, shareURL: req.shareURL, state: .pending,
                                                 joinedAt: now(), joinDay: day(in: req.timeZoneID), timeZoneID: req.timeZoneID,
                                                 doorZone: door.name)
                changed.insert(req.userID)
                firstJoin = true
            }
            _ = firstJoin   // the door is not closed here; it is deleted once the decision is read (decision D2, review point 1)
        }
    }

    /// After a decision is written and the joiner has read it (they re-leave the door, so their request record stays but
    /// their participation is gone), delete the door. Deleting the door, not `publicPermission = .none`, is the only safe
    /// close: `.none` would drop the joiner before they read the decision (review point 1).
    private func retireDecidedDoors(_ id: UUID, r: RemoteGroup, roster: [UserID: RosterEntry]) async throws {
        for door in r.doorZones {
            let records = await backend.records(in: door)
            let requests = records.filter { $0.kind == Kind.joinRequest }
            guard !requests.isEmpty else { continue }
            // Every request in this door is decided, and the joiner has left (no non-owner participant remains).
            let allDecided = requests.allSatisfy { req in
                guard let r: JoinRequest = SharedCodec.decode(req.payload) else { return true }
                return roster[r.userID].map { $0.state != .pending } ?? false
            }
            let others = (try? await backend.participants(of: door).filter { $0.userID != r.myUserID }) ?? []
            if allDecided && others.isEmpty {
                try? await backend.deleteZone(door)
                editRemote(id) { $0.doorZones.removeAll { $0 == door } }
            }
        }
    }

    // MARK: Publishing my data

    /// Writes my card, heartbeat, linked habits, results and flame days into my own zone. Only what changed is sent.
    func publishMine(_ id: UUID) async throws {
        guard let g = group(id), let r = g.remote, r.role != .joiner, r.endedReason == nil else { return }
        let mem = g.members.first(where: \.isMe)
        var wanted: [String: RecordDraft] = [:]
        func add(_ name: String, _ kind: String, _ payload: Data) {
            wanted[name] = RecordDraft(zone: r.myZone, name: name, kind: kind, payload: payload)
        }
        let joinDay = mem?.joinDay ?? g.createdDay
        add(Names.card, Kind.memberCard, SharedCodec.encode(MemberCard(userID: r.myUserID, name: displayName(), joinDay: joinDay, timeZoneID: timeZone.identifier)))
        let days = (mem?.heartbeatDays ?? []).union([today]).sorted().suffix(30)
        add(Names.heartbeat, Kind.heartbeat, SharedCodec.encode(HeartbeatPayload(days: Array(days))))
        for l in g.links(of: AppData.meID) {
            let habit = store.snapshot.habits.first { $0.id == l.habitID }
            add(Names.link(l.habitID), Kind.link, SharedCodec.encode(LinkPayload(
                habitID: l.habitID, name: habit?.name ?? l.name ?? "", emoji: habit?.emoji ?? l.emoji ?? "⭐️",
                isSleep: l.isSleep, linkedDay: l.linkedDay, unlinkedDay: l.unlinkedDay, showHistory: l.showHistory,
                schedule: habit?.schedule ?? l.schedule)))
            for res in store.snapshot.results where res.memberID == AppData.meID && res.habitID == l.habitID {
                if !l.showHistory && res.day < joinDay { continue }       // "Show my streak from before I joined" is off
                // Privacy (decision 2): the group gets the day only, never the minute. `updatedAt` is coarsened to the
                // start of the result's own local day, so a bedtime tap does not reveal the exact bedtime.
                let coarse = res.day.start(in: TimeZone(identifier: res.timeZoneID) ?? timeZone)
                add(Names.result(res.habitID, res.day), Kind.result, SharedCodec.encode(ResultPayload(
                    habitID: res.habitID, day: res.day, status: res.status, updatedAt: coarse,
                    timeZoneID: res.timeZoneID, settled: res.settled, saved: res.saved ? true : nil)))
            }
            // My exceptions and planned breaks for this habit (recent and upcoming). A cancelled break is no longer
            // wanted, so its record is deleted below and members see the change.
            for e in store.snapshot.exceptions where e.ownerID == nil && e.habitID == l.habitID && e.endDay >= today.adding(-90) {
                add(Names.exception(e.id), Kind.exception, SharedCodec.encode(ExceptionPayload(
                    id: e.id, habitID: e.habitID, startDay: e.startDay, endDay: e.endDay, reason: e.reason.rawValue,
                    state: e.state.rawValue, note: e.shareNote && !e.note.isEmpty ? e.note : nil)))
            }
            // Days kept by a streak save (my own, held in AppData.savedDays). Published as a settled miss + saved flag:
            // a peer from before the feature reads a miss (version-safe); a new peer treats me as not counted that day.
            for day in (store.snapshot.savedDays[l.habitID.uuidString] ?? []) {
                if !l.showHistory && day < joinDay { continue }
                let coarse = day.start(in: timeZone)
                add(Names.result(l.habitID, day), Kind.result, SharedCodec.encode(ResultPayload(
                    habitID: l.habitID, day: day, status: .failed, updatedAt: coarse,
                    timeZoneID: timeZone.identifier, settled: true, saved: true)))
            }
        }
        let existing = await backend.records(in: r.myZone)
        let byName = Dictionary(existing.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // No flame days in a member zone: a member must not be able to publish a flame record (review point 2).
        // Each phone computes the ledger from results; the owner alone writes the shared ledger, into the hub (below).
        let toSave = wanted.values.filter { byName[$0.name]?.payload != $0.payload }
        let stale = existing.filter { ($0.kind == Kind.result || $0.kind == Kind.link || $0.kind == Kind.flameDay
                                       || $0.kind == Kind.exception) && wanted[$0.name] == nil }.map(\.name)
        if !toSave.isEmpty { try await backend.save(Array(toSave)) }
        if !stale.isEmpty { try await backend.delete(stale, in: r.myZone) }

        // The owner publishes the flame ledger into the hub, write-once, so a phone that joined later has the history
        // for days before it arrived. Everyone else computes the same ledger from results and ignores a stale copy.
        if r.role == .owner, let hub = r.hubZone {
            let have = Dictionary((await backend.records(in: hub)).filter { $0.kind == Kind.flameDay }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            let newDays = g.ledger.filter { have[Names.flame($0.day)] == nil }.map {
                RecordDraft(zone: hub, name: Names.flame($0.day), kind: Kind.flameDay, payload: SharedCodec.encode($0))
            }
            if !newDays.isEmpty { try await backend.save(newDays) }
        }
    }

    // MARK: Importing other people's data

    /// Reads the hub and every accepted member zone, and updates this phone's copy of the group.
    func importRemote(_ id: UUID) async {
        guard let g = group(id), let r = g.remote, let hub = r.hubZone else { return }
        let hubRecords = await backend.records(in: hub)
        let info: GroupInfo? = hubRecords.first { $0.name == Names.group && $0.lastModifiedBy == hub.owner }.flatMap { SharedCodec.decode($0.payload) }
        let visible = Set(await backend.visibleZones())
        let rosterSize = r.roster.filter { $0.state == .approved }.count

        var members: [Membership] = []
        var links: [GroupLink] = []
        var results: [DayResult] = []
        var exceptions: [StreakException] = []
        // History from before this phone joined comes only from the hub owner's ledger, range-checked (review points 2, 9).
        var flame: [LocalDay: FlameDay] = [:]
        for f in g.ledger { flame[f.day] = f }
        for rec in hubRecords where rec.kind == Kind.flameDay && rec.lastModifiedBy == hub.owner {
            guard let f: FlameDay = SharedCodec.decode(rec.payload), f.day <= today else { continue }
            // Conflict rule (decision 3): the owner's entry wins. If this phone is not the owner, the owner's hub entry
            // replaces our locally computed one for that day; the owner keeps its own.
            let capped = FlameDay(day: f.day, countedMembers: max(0, min(f.countedMembers, max(rosterSize, 1))), complete: f.complete)
            if r.role == .owner { if flame[f.day] == nil { flame[f.day] = capped } }
            else { flame[f.day] = capped }
        }

        var leftIDs = Set<UUID>()
        for e in r.roster where e.userID != r.myUserID && (e.state == .pending || e.state == .approved || e.state == .left) {
            let mid = UserKey.uuid(e.userID)
            let zone = memberZone(id, e.userID)
            var card: MemberCard?
            var heartbeats: Set<LocalDay> = [e.joinDay]
            if e.state == .left { leftIDs.insert(mid) }
            if visible.contains(zone) && e.state != .left {
                // Only records this person both created and last changed (review point 7); range-check every payload (9).
                for rec in await backend.records(in: zone) where rec.creator == e.userID && rec.lastModifiedBy == e.userID {
                    switch rec.kind {
                    case Kind.memberCard: card = SharedCodec.decode(rec.payload)
                    case Kind.heartbeat:
                        let days = (SharedCodec.decode(rec.payload) as HeartbeatPayload?)?.days ?? []
                        heartbeats.formUnion(days.filter { $0 <= today }.suffix(Limits.heartbeatDays))
                    case Kind.link where links.count < Limits.recordsPerZone:
                        if let l: LinkPayload = SharedCodec.decode(rec.payload) {
                            // Validate and limit the schedule like any other payload from another person's zone.
                            links.append(GroupLink(memberID: mid, habitID: l.habitID, isSleep: l.isSleep, linkedDay: l.linkedDay,
                                                   unlinkedDay: l.unlinkedDay, showHistory: l.showHistory,
                                                   name: Limits.clean(l.name, max: 40), emoji: Limits.emoji(l.emoji, fallback: "⭐"),
                                                   schedule: (l.schedule ?? .daily).validated()))
                        }
                    case Kind.exception where exceptions.count < 200:
                        // Read only from the member's own zone (creator and last modifier checked above), validated.
                        if let p: ExceptionPayload = SharedCodec.decode(rec.payload),
                           let exc = p.validated(owner: mid, joinDay: e.joinDay, today: today, now: now()) {
                            exceptions.append(exc)
                        }
                    case Kind.result where results.count < Limits.recordsPerZone:
                        if let p: ResultPayload = SharedCodec.decode(rec.payload), Limits.plausibleDay(p.day, joinDay: e.joinDay, today: today) {
                            // A member cannot settle a day that has not ended in their own time zone (review point 9).
                            let settled = p.settled && Limits.dayHasEnded(p.day, tzID: p.timeZoneID, now: now())
                            // `saved` is only honoured in the owner's OWN zone (the loop reads records created and last
                            // modified by `e.userID`), so a forged "saved" for someone else never reaches here.
                            results.append(DayResult(memberID: mid, habitID: p.habitID, day: p.day, status: p.status,
                                                     updatedAt: p.updatedAt, timeZoneID: p.timeZoneID, settled: settled,
                                                     saved: p.saved == true))
                        }
                    default: break
                    }
                }
            }
            members.append(Membership(memberID: mid, name: Limits.clean(card?.name ?? e.name, max: 40), joinedAt: e.joinedAt, joinDay: e.joinDay,
                                      leftDay: e.state == .left ? (e.leftDay ?? e.joinDay) : nil,
                                      state: e.state == .pending ? .pending : .approved, isDemo: false, userID: e.userID,
                                      timeZoneID: card?.timeZoneID ?? e.timeZoneID, heartbeatDays: heartbeats))
        }

        let remoteIDs = Set(members.map(\.memberID))
        store.update { d in
            guard let i = d.groups.firstIndex(where: { $0.id == id }) else { return }
            let me = d.groups[i].members.filter(\.isMe)
            d.groups[i].members = me + members
            d.groups[i].links = d.groups[i].links.filter { $0.memberID == AppData.meID } + links
            // Merge the ledger inside the closure, so a day that `refresh()` appended while this import awaited is not
            // lost (review point 20). Existing days win (write-once); import only fills gaps.
            var merged = flame
            for f in d.groups[i].ledger where merged[f.day] == nil { merged[f.day] = f }
            d.groups[i].ledger = merged.values.sorted { $0.day < $1.day }
            // People who left take their results and habits with them (plan D4). The anonymous ledger stays.
            d.groups[i].links.removeAll { leftIDs.contains($0.memberID) }
            let usedElsewhere = Set(d.groups.enumerated().filter { $0.offset != i }.flatMap { $0.element.links.map(\.memberID) })
            d.results.removeAll { leftIDs.contains($0.memberID) && !usedElsewhere.contains($0.memberID) }
            // Members' exceptions: replace what this group's members published (a cancelled break disappears).
            d.exceptions.removeAll { e in e.ownerID.map { remoteIDs.contains($0) || leftIDs.contains($0) } ?? false }
            d.exceptions += exceptions
            if let info {
                d.groups[i].name = Limits.clean(info.name, max: 40)
                d.groups[i].emoji = Limits.emoji(info.emoji, fallback: "👨‍👩‍👧")
                d.groups[i].suggestedGoal = info.goal
            }
            // Results of other people: a settled day never changes once stored; otherwise the merge rule decides.
            var index: [GroupStreakRules.Key: Int] = [:]
            for (k, r) in d.results.enumerated() where remoteIDs.contains(r.memberID) {
                index[.init(memberID: r.memberID, habitID: r.habitID, day: r.day)] = k
            }
            for incoming in results {
                let key = GroupStreakRules.Key(memberID: incoming.memberID, habitID: incoming.habitID, day: incoming.day)
                if let k = index[key] {
                    d.results[k] = ResultMerge.accept(incoming: incoming, existing: d.results[k], dayIsFinal: d.results[k].settled)
                } else {
                    d.results.append(incoming)
                }
            }
        }
    }
}
