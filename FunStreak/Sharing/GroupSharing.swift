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
        let g = FriendGroup(id: gid, name: info.name, emoji: info.emoji, createdAt: stamp, createdDay: today,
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
        guard let r = remote(of: id), let door = r.doorZone else { return }
        // Only the owner's own answer counts: a joiner can write into the door too (review point 18).
        let records = await backend.records(in: door)
        guard let rec = records.first(where: { $0.name == Names.decision(r.myUserID) && $0.lastModifiedBy == door.owner }),
              let decision: Decision = SharedCodec.decode(rec.payload) else { return }
        guard decision.approved, let text = decision.hubURL, let url = URL(string: text) else {
            editRemote(id) { $0.joinState = .declined }
            return
        }
        let hub = try await backend.acceptShare(url)
        guard hub.owner == r.ownerUserID else {                      // a link that points to someone else's zone
            try? await backend.leave(zone: hub)
            throw BackendError.other("hub owner mismatch")
        }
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
        // The door has done its job: leave it, so nobody keeps a way to write into the owner's zones (review point 18).
        try? await backend.leave(zone: door)
        editRemote(id) { $0.doorZone = nil }
        try await backend.sync()
        try await reconcileMember(id)
    }

    func memberZone(_ id: UUID, _ user: UserID) -> ZoneRef { ZoneRef(name: GroupZones.member(id, user: user), owner: user) }

    func reconcileMember(_ id: UUID) async throws {
        guard var r = remote(of: id), let hub = r.hubZone else { return }
        let me = r.myUserID
        let isOwner = r.role == .owner

        // 0. The hub is gone: someone rebuilt it, the owner left, or I was removed (plan D3).
        let visibleNow = Set(await backend.visibleZones())
        guard visibleNow.contains(hub) else {
            try await handleHubGone(id)
            return
        }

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

        // 1b. A member whose zone I had accepted and that has vanished has left (the owner writes it down, plan D4).
        let vanished = r.acceptedZones.filter { !visibleNow.contains($0) }
        if isOwner {
            for z in vanished {
                if var e = roster[z.owner], e.state == .approved {
                    e.state = .left
                    e.leftDay = day(in: e.timeZoneID)
                    roster[z.owner] = e
                    changed.insert(z.owner)
                }
            }
        }
        r.acceptedZones.removeAll { vanished.contains($0) }

        // 2. The owner reads its doors for new requests.
        if isOwner { try await collectRequests(id, r: r, roster: &roster, changed: &changed) }

        // 3. Accept the zones of approved members. A link that leads to a zone someone else owns is refused (review point 19).
        let accepted = Set(r.acceptedZones)
        let visible = visibleNow
        for e in roster.values where e.state == .approved && e.userID != me {
            let expected = memberZone(id, e.userID)
            if accepted.contains(expected) && visible.contains(expected) { continue }
            guard let url = URL(string: e.shareURL) else { continue }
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
        let nowVisible = Set(await backend.visibleZones())
        r.acceptedZones.removeAll { !nowVisible.contains($0) }     // a zone that vanished is no longer accepted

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
        }

        // 6. Every member adds the people who were let in to its own zone (idempotent, safe when several phones do it).
        // Legit = the person who started the group, or someone an approved member voted for.
        let have = Set(try await backend.participants(of: r.myZone).map(\.userID))
        for e in roster.values where e.state == .approved && e.userID != me && !have.contains(e.userID) {
            if e.userID == hub.owner || JoinDecisionRules.decide(ballots[e.userID] ?? []) == true {
                try await backend.addParticipant(e.userID, to: r.myZone, permission: .readOnly)
            }
        }

        // 6b. People who left or were removed lose access to my zone. For a removal I also write a receipt, so the owner can
        // show "removal pending" until every phone has acted (review point 17).
        let mine = Set(await backend.records(in: r.myZone).map(\.name))
        for e in roster.values where (e.state == .removed || e.state == .left) && e.userID != me {
            if have.contains(e.userID) { try await backend.removeParticipant(e.userID, from: r.myZone) }
            if e.state == .removed && !mine.contains(Names.removalAck(e.userID)) {
                try await backend.save([RecordDraft(zone: r.myZone, name: Names.removalAck(e.userID), kind: Kind.removalAck,
                                                    payload: SharedCodec.encode(RemovalAck(userID: e.userID)))])
            }
        }

        store.update { d in
            guard let i = d.groups.firstIndex(where: { $0.id == id }) else { return }
            d.groups[i].remote?.acceptedZones = r.acceptedZones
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
            // The link closes after the first join. People who already got in keep their access (UNVERIFIED(U5)).
            if firstJoin { try await backend.setPublicPermission(.none, zone: door) }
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
                isSleep: l.isSleep, linkedDay: l.linkedDay, unlinkedDay: l.unlinkedDay, showHistory: l.showHistory)))
            for res in store.snapshot.results where res.memberID == AppData.meID && res.habitID == l.habitID {
                if !l.showHistory && res.day < joinDay { continue }       // "Show my streak from before I joined" is off
                add(Names.result(res.habitID, res.day), Kind.result, SharedCodec.encode(ResultPayload(
                    habitID: res.habitID, day: res.day, status: res.status, updatedAt: res.updatedAt,
                    timeZoneID: res.timeZoneID, settled: res.settled)))
            }
        }
        let existing = await backend.records(in: r.myZone)
        let byName = Dictionary(existing.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        // Flame days are write-once (plan §3.7): never rewritten.
        for f in g.ledger where byName[Names.flame(f.day)] == nil { add(Names.flame(f.day), Kind.flameDay, SharedCodec.encode(f)) }
        let toSave = wanted.values.filter { byName[$0.name]?.payload != $0.payload && !($0.kind == Kind.flameDay && byName[$0.name] != nil) }
        let stale = existing.filter { ($0.kind == Kind.result || $0.kind == Kind.link) && wanted[$0.name] == nil }.map(\.name)
        if !toSave.isEmpty { try await backend.save(Array(toSave)) }
        if !stale.isEmpty { try await backend.delete(stale, in: r.myZone) }
    }

    // MARK: Importing other people's data

    /// Reads the hub and every accepted member zone, and updates this phone's copy of the group.
    func importRemote(_ id: UUID) async {
        guard let g = group(id), let r = g.remote, let hub = r.hubZone else { return }
        let hubRecords = await backend.records(in: hub)
        let info: GroupInfo? = hubRecords.first { $0.name == Names.group && $0.lastModifiedBy == hub.owner }.flatMap { SharedCodec.decode($0.payload) }
        let visible = Set(await backend.visibleZones())

        var members: [Membership] = []
        var links: [GroupLink] = []
        var results: [DayResult] = []
        var flame: [LocalDay: FlameDay] = [:]
        for f in g.ledger { flame[f.day] = f }

        var leftIDs = Set<UUID>()
        for e in r.roster where e.userID != r.myUserID && (e.state == .pending || e.state == .approved || e.state == .left) {
            let mid = UserKey.uuid(e.userID)
            let zone = memberZone(id, e.userID)
            var card: MemberCard?
            var heartbeats: Set<LocalDay> = [e.joinDay]
            if e.state == .left { leftIDs.insert(mid) }
            if visible.contains(zone) && e.state != .left {
                for rec in await backend.records(in: zone) where rec.creator == e.userID {      // only what that person wrote
                    switch rec.kind {
                    case Kind.memberCard: card = SharedCodec.decode(rec.payload)
                    case Kind.heartbeat: heartbeats.formUnion((SharedCodec.decode(rec.payload) as HeartbeatPayload?)?.days ?? [])
                    case Kind.link:
                        if let l: LinkPayload = SharedCodec.decode(rec.payload) {
                            links.append(GroupLink(memberID: mid, habitID: l.habitID, isSleep: l.isSleep, linkedDay: l.linkedDay,
                                                   unlinkedDay: l.unlinkedDay, showHistory: l.showHistory, name: l.name, emoji: l.emoji))
                        }
                    case Kind.result:
                        if let p: ResultPayload = SharedCodec.decode(rec.payload) {
                            results.append(DayResult(memberID: mid, habitID: p.habitID, day: p.day, status: p.status,
                                                     updatedAt: p.updatedAt, timeZoneID: p.timeZoneID, settled: p.settled))
                        }
                    case Kind.flameDay:
                        if let f: FlameDay = SharedCodec.decode(rec.payload), flame[f.day] == nil { flame[f.day] = f }
                    default: break
                    }
                }
            }
            members.append(Membership(memberID: mid, name: card?.name ?? e.name, joinedAt: e.joinedAt, joinDay: e.joinDay,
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
            d.groups[i].ledger = flame.values.sorted { $0.day < $1.day }
            // People who left take their results and habits with them (plan D4). The anonymous ledger stays.
            d.groups[i].links.removeAll { leftIDs.contains($0.memberID) }
            let usedElsewhere = Set(d.groups.enumerated().filter { $0.offset != i }.flatMap { $0.element.links.map(\.memberID) })
            d.results.removeAll { leftIDs.contains($0.memberID) && !usedElsewhere.contains($0.memberID) }
            if let info { d.groups[i].name = info.name; d.groups[i].emoji = info.emoji; d.groups[i].suggestedGoal = info.goal }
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
