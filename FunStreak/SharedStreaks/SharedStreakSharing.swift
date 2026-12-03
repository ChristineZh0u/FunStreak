import Foundation

/// Hello an invitee leaves in the private inbox the owner opened for them. `joinDay` is the invitee's own local day of
/// acceptance; the owner copies it into the roster unchanged and never rewrites it (§15 #4).
struct SharedHello: Codable, Equatable {
    var userID: String
    var name: String
    var shareURL: String
    var timeZoneID: String
    var joinDay: LocalDay
}

enum SharedHelloKind { static let hello = "sharedHello" }

/// An accepted invitation waiting for the person to pick or create the habit to link (the join sheet).
struct PendingSharedJoin: Equatable, Identifiable {
    var id: UUID { streakID }
    var streakID: UUID
    var goal: SharedStreakGoal
    var createdDay: LocalDay
    var hub: ZoneRef
    var hubURL: URL
}

/// The iCloud side of shared streaks (plan M3). Reuses the group model: an invite-only private hub owned by the creator
/// (goal, roster, judged periods), a read-only zone per person (their link, results, heartbeat, breaks), and a private
/// inbox per invitee for their hello. Pure rules decide everything; this only moves validated records.
final class SharedStreakSharing {
    let backend: SharingBackend
    let store: LocalStore
    let now: () -> Date
    let timeZone: TimeZone
    let displayName: () -> String
    /// The habit ID of a person who has not published a link yet (they count as not taking part).
    static let noHabit = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    /// Cap for NEW invites only; people already in stay (§15 #22, Q6).
    static let inviteCap = 8

    init(backend: SharingBackend, store: LocalStore, now: @escaping () -> Date, timeZone: TimeZone, displayName: @escaping () -> String) {
        self.backend = backend; self.store = store; self.now = now; self.timeZone = timeZone; self.displayName = displayName
    }

    var today: LocalDay { LocalDay(now(), in: timeZone) }

    func streak(_ id: UUID) -> SharedStreak? { store.snapshot.sharedStreaks.first { $0.id == id } }

    func edit(_ id: UUID, _ change: (inout SharedStreak) -> Void) {
        store.update { d in if let i = d.sharedStreaks.firstIndex(where: { $0.id == id }) { change(&d.sharedStreaks[i]) } }
    }

    func memberZone(_ id: UUID, _ user: UserID) -> ZoneRef { ZoneRef(name: SharedZones.member(id, user: user), owner: user) }

    /// A person's member ID for one stay. A rejoin has another join day, so it is a new membership (§15 #3).
    static func memberID(_ user: UserID, joinDay: LocalDay) -> UUID { UserKey.uuid("\(user)|\(joinDay)") }

    // MARK: Share and invite

    /// Puts a local shared streak (I am the creator) into iCloud: a private hub with the goal and my roster entry, and my
    /// own zone.
    func share(_ id: UUID) async throws {
        guard let s = streak(id), s.cloud == nil, let me0 = s.members.first(where: { $0.memberID == AppData.meID }) else { return }
        let me = try await backend.currentUser()
        let hub = try await backend.ensureZone(SharedZones.hub(id))
        let mine = try await backend.ensureZone(SharedZones.member(id, user: me))
        let hubURL = try await backend.createShare(zone: hub, publicPermission: .none, title: s.goal.name)
        let myURL = try await backend.createShare(zone: mine, publicPermission: .none, title: s.goal.name)
        let entry = RosterEntry(userID: me, name: displayName(), shareURL: myURL.absoluteString, state: .approved,
                                joinedAt: now(), joinDay: me0.joinDay, timeZoneID: timeZone.identifier)
        edit(id) { st in
            st.cloud = SharedCloud(myUserID: me, ownerUserID: me, hubZone: hub, hubShareURL: hubURL.absoluteString,
                                   myZone: mine, myShareURL: myURL.absoluteString, roster: [entry])
            if let i = st.members.firstIndex(where: { $0.memberID == AppData.meID }) { st.members[i].userID = me }
        }
        try await backend.save([
            RecordDraft(zone: hub, name: SharedNames.goal, kind: SharedKind.goal,
                        payload: SharedCodec.encode(SharedRecordRules.payload(streak(id)!, owner: me))),
            RecordDraft(zone: hub, name: Names.roster(me), kind: Kind.roster, payload: SharedCodec.encode(entry)),
        ])
        try await publishMine(id)
    }

    /// Owner only: invites someone by iCloud email or phone as a read-only participant of the hub.
    @discardableResult
    func invite(_ id: UUID, lookup: String) async throws -> UserID {
        guard let c = streak(id)?.cloud else { throw SharingError.notShared }
        guard c.isOwner else { throw SharingError.notOwner }
        let inOrInvited = c.roster.filter { $0.state == .approved || $0.state == .pending }.count + c.invitedNames.count
        guard inOrInvited < Self.inviteCap else { throw SharingError.groupFull }
        return try await backend.addParticipant(lookup: lookup, to: c.hubZone, permission: .readOnly)
    }

    // MARK: Accepting an invitation

    /// Step 1 of joining: accept the hub and read its goal, for the join sheet. Only a shared-streak hub whose owner
    /// invited me works (a forwarded link is refused by the server).
    func accept(_ url: URL) async throws -> PendingSharedJoin {
        if let peeked = try? await backend.peekShare(url), !SharedZones.isHub(peeked.name) { throw SharingError.notAGroupInvite }
        let hub = try await backend.acceptShare(url)
        guard SharedZones.isHub(hub.name) else { try? await backend.leave(zone: hub); throw SharingError.notAGroupInvite }
        var goal = await backend.records(in: hub).lazy.compactMap { SharedRecordRules.goal($0, hub: hub) }.first
        if goal == nil { try await backend.sync(); goal = await backend.records(in: hub).lazy.compactMap { SharedRecordRules.goal($0, hub: hub) }.first }
        guard let goal else { throw SharingError.noGroupInfo }
        if streak(goal.streakID) != nil { throw SharingError.alreadyInGroup }
        return PendingSharedJoin(streakID: goal.streakID, goal: goal.goal, createdDay: goal.createdDay, hub: hub, hubURL: url)
    }

    /// Step 2: I picked (or made) the habit to link. My zone is made, and the owner's phone sets me up through my inbox.
    func join(_ p: PendingSharedJoin, habit: UUID) async throws {
        let me = try await backend.currentUser()
        let mine = try await backend.ensureZone(SharedZones.member(p.streakID, user: me))
        let myURL: URL
        if let existing = await backend.shareURL(for: mine) { myURL = existing }
        else { myURL = try await backend.createShare(zone: mine, publicPermission: .none, title: p.goal.name) }
        let joinDay = today
        let member = SharedStreakMember(memberID: AppData.meID, userID: me, name: displayName(), habitID: habit, joinDay: joinDay,
                                        timeZoneID: timeZone.identifier, heartbeatDays: [joinDay])
        let s = SharedStreak(id: p.streakID, goal: p.goal, members: [member], createdDay: p.createdDay,
                             cloud: SharedCloud(myUserID: me, ownerUserID: p.hub.owner, hubZone: p.hub, hubShareURL: p.hubURL.absoluteString,
                                                myZone: mine, myShareURL: myURL.absoluteString, joinState: .joining))
        store.update { $0.sharedStreaks.append(s) }
        try? await reconcile(p.streakID)
    }

    // MARK: Reconcile

    @discardableResult
    func reconcileAll() async throws -> [UUID: Error] {
        try await backend.sync()
        var failures: [UUID: Error] = [:]
        for s in store.snapshot.sharedStreaks where s.cloud != nil && s.endedDay == nil {
            do { try await reconcile(s.id) } catch { failures[s.id] = error }
        }
        try? await backend.sync()
        return failures
    }

    func reconcile(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud else { return }
        let visible = Set(await backend.visibleZones())
        guard visible.contains(c.hubZone) else {
            if c.joinState == .joined { try await handleHubGone(id) }    // the owner left, or I was removed
            return
        }
        if c.hubMissingStreak != 0 { edit(id) { $0.cloud?.hubMissingStreak = 0 } }
        let hubRecords = await backend.records(in: c.hubZone)
        var roster: [UserID: RosterEntry] = [:]
        for rec in hubRecords where rec.kind == Kind.roster && rec.lastModifiedBy == c.hubZone.owner && rec.creator == c.hubZone.owner {
            if let e: RosterEntry = SharedCodec.decode(rec.payload) { roster[e.userID] = e }
        }
        if c.joinState == .joining { try await reconcileJoiner(id, c, roster: roster); return }

        // The goal and the owner's judged periods (owner's own records only).
        let goal = hubRecords.lazy.compactMap { SharedRecordRules.goal($0, hub: c.hubZone) }.first
        let ownerRuns = hubRecords.lazy.compactMap { SharedRecordRules.runs($0, hub: c.hubZone, streakID: id) }.first
        if !c.isOwner, goal?.endedDay != nil {
            edit(id) { $0.endedDay = goal?.endedDay }
            await ended(id)
            return
        }
        var changed = Set<UserID>()
        // Someone whose zone vanished on two syncs in a row has left (the owner records it).
        let missingNow = c.acceptedZones.filter { !visible.contains($0) }
        let confirmedGone = Set(missingNow.filter { c.zonesMissingOnce.contains($0) })
        if c.isOwner {
            for z in confirmedGone {
                if var e = roster[z.owner], e.state == .approved {
                    e.state = .left
                    e.leftDay = today
                    roster[z.owner] = e
                    changed.insert(z.owner)
                }
            }
        }
        let hubParticipants = try? await backend.participants(of: c.hubZone)
        if c.isOwner, let hubParticipants {
            try await processInvitees(id, c, hubParticipants: hubParticipants, roster: &roster, changed: &changed, visible: visible)
        }
        if c.isOwner, !changed.isEmpty {
            try await backend.save(changed.compactMap { roster[$0] }.map {
                RecordDraft(zone: c.hubZone, name: Names.roster($0.userID), kind: Kind.roster, payload: SharedCodec.encode($0))
            })
        }

        // Accept the zones of the others who are in. A pointer to a zone that is not that person's is refused.
        var accepted = Set(c.acceptedZones).subtracting(confirmedGone)
        for e in roster.values where e.state == .approved && e.userID != c.myUserID {
            let expected = memberZone(id, e.userID)
            if accepted.contains(expected) && visible.contains(expected) { continue }
            guard let url = URL(string: e.shareURL) else { continue }
            if let peeked = try? await backend.peekShare(url), peeked != expected { continue }
            do {
                let zone = try await backend.acceptShare(url)
                if zone == expected { accepted.insert(zone) } else { try? await backend.leave(zone: zone) }
            } catch BackendError.notInvited { continue } catch BackendError.invalidShareURL { continue }
        }

        // Add to my zone exactly the people who are in (approved and accepted on the hub), never earlier.
        var myParticipants = Set(c.myParticipants)
        if let hubParticipants {
            let want = JoinDecisionRules.membersToAdd(roster: Array(roster.values), hubParticipants: hubParticipants,
                                                      owner: c.hubZone.owner, me: c.myUserID)
            for user in want.subtracting(myParticipants) {
                try await backend.addParticipant(user, to: c.myZone, permission: .readOnly)
                myParticipants.insert(user)
            }
        }
        // People who left or were removed lose access to my zone.
        for e in roster.values where (e.state == .removed || e.state == .left) && myParticipants.contains(e.userID) {
            try? await backend.removeParticipant(e.userID, from: c.myZone)
            myParticipants.remove(e.userID)
        }
        let invited = (hubParticipants ?? []).filter { p in p.invited && p.userID != c.myUserID && roster[p.userID]?.state != .approved }
            .map { Limits.clean($0.displayName ?? roster[$0.userID]?.name ?? "", max: 40) }.sorted()

        edit(id) { st in
            st.cloud?.roster = roster.values.sorted { ($0.joinedAt, $0.userID) < ($1.joinedAt, $1.userID) }
            st.cloud?.acceptedZones = Array(accepted)
            st.cloud?.myParticipants = Array(myParticipants)
            st.cloud?.zonesMissingOnce = missingNow.filter { !confirmedGone.contains($0) }
            if hubParticipants != nil { st.cloud?.invitedNames = invited }
            if let goal, !c.isOwner {
                st.goal.name = goal.goal.name
                st.goal.emoji = goal.goal.emoji
                st.goal.targetChanges = goal.goal.targetChanges
                st.unsupported = goal.unsupported
                st.endedDay = goal.endedDay
            }
            if !c.isOwner { st.ownerLedger = ownerRuns }
        }
        try await publishMine(id)
        await importOthers(id)
        if c.isOwner { try await publishPeriods(id) }
    }

    /// Owner: an invitee who accepted gets a private inbox and a pending roster entry; their hello approves them with
    /// the join day they wrote; someone no longer on the hub is removed.
    private func processInvitees(_ id: UUID, _ c: SharedCloud, hubParticipants: [ParticipantInfo],
                                 roster: inout [UserID: RosterEntry], changed: inout Set<UserID>, visible: Set<ZoneRef>) async throws {
        let me = c.myUserID
        for p in hubParticipants where p.invited && p.accepted && p.userID != me && roster[p.userID] == nil {
            let inbox = try await backend.ensureZone(SharedZones.inbox(id, user: p.userID))
            let url: URL
            if let existing = await backend.shareURL(for: inbox) { url = existing }
            else { url = try await backend.createShare(zone: inbox, publicPermission: .none, title: "inbox") }
            try await backend.addParticipant(p.userID, to: inbox, permission: .readWrite)
            roster[p.userID] = RosterEntry(userID: p.userID, name: Limits.clean(p.displayName ?? "", max: 40), shareURL: "",
                                           state: .pending, joinedAt: now(), joinDay: today, timeZoneID: timeZone.identifier,
                                           inboxURL: url.absoluteString)
            changed.insert(p.userID)
            edit(id) { if !($0.cloud?.inboxes.contains(inbox) ?? true) { $0.cloud?.inboxes.append(inbox) } }
        }
        for var e in roster.values where e.state == .pending {
            let inbox = ZoneRef(name: SharedZones.inbox(id, user: e.userID), owner: me)
            for rec in await backend.records(in: inbox) where rec.kind == SharedHelloKind.hello {
                guard rec.creator == e.userID, rec.lastModifiedBy == e.userID,
                      let hello: SharedHello = SharedCodec.decode(rec.payload), hello.userID == e.userID,
                      URL(string: hello.shareURL) != nil else { continue }
                // The join day is the invitee's own; it must be plausible (from when the owner saw them accept, give or
                // take a day for time zones) and is never changed afterwards.
                let joinDay = min(max(hello.joinDay, e.joinDay.adding(-1)), today.adding(1))
                e.name = Limits.clean(hello.name, max: 40)
                e.shareURL = hello.shareURL
                e.timeZoneID = TimeZone(identifier: hello.timeZoneID) != nil ? hello.timeZoneID : e.timeZoneID
                e.joinDay = joinDay
                e.state = .approved
                e.inboxURL = nil
                roster[e.userID] = e
                changed.insert(e.userID)
                try? await backend.deleteZone(inbox)
                edit(id) { $0.cloud?.inboxes.removeAll { $0 == inbox } }
                break
            }
        }
        let onHub = Set(hubParticipants.map(\.userID))
        for var e in roster.values where (e.state == .approved || e.state == .pending) && e.userID != me && !onHub.contains(e.userID) {
            // A member who LEFT also drops off the hub, but deletes their zone: the two-sync "left" rule handles them.
            if e.state == .approved && !visible.contains(memberZone(id, e.userID)) { continue }
            e.state = .removed
            e.leftDay = today
            roster[e.userID] = e
            changed.insert(e.userID)
        }
    }

    /// An invitee: when the owner's roster has my inbox, leave my hello there; when it says approved, I am in.
    private func reconcileJoiner(_ id: UUID, _ c: SharedCloud, roster: [UserID: RosterEntry]) async throws {
        guard let entry = roster[c.myUserID] else { return }
        switch entry.state {
        case .pending:
            guard let text = entry.inboxURL, let url = URL(string: text) else { return }
            let expected = ZoneRef(name: SharedZones.inbox(id, user: c.myUserID), owner: c.hubZone.owner)
            if let peeked = try? await backend.peekShare(url), peeked != expected { return }
            let inbox = try await backend.acceptShare(url)
            guard inbox == expected else { try? await backend.leave(zone: inbox); return }
            let joinDay = streak(id)?.members.first { $0.memberID == AppData.meID }?.joinDay ?? today
            let hello = SharedHello(userID: c.myUserID, name: displayName(), shareURL: c.myShareURL,
                                    timeZoneID: timeZone.identifier, joinDay: joinDay)
            try await backend.save([RecordDraft(zone: inbox, name: Names.hello(c.myUserID), kind: SharedHelloKind.hello,
                                                payload: SharedCodec.encode(hello))])
            edit(id) { $0.cloud?.inbox = inbox }
        case .approved:
            if let inbox = c.inbox { try? await backend.leave(zone: inbox) }
            edit(id) { st in
                st.cloud?.joinState = .joined
                st.cloud?.inbox = nil
                // The roster's join day is the one I wrote; keep mine in step with it.
                if let i = st.members.firstIndex(where: { $0.memberID == AppData.meID }) { st.members[i].joinDay = entry.joinDay }
            }
            try await backend.sync()
            try await reconcile(id)
        case .removed, .declined, .left:
            edit(id) { $0.cloud?.joinState = .removed }
        }
    }

    // MARK: Publishing my part

    /// My link, heartbeat, the linked habit's results from my join day on, and my breaks for that habit.
    func publishMine(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud, c.joinState == .joined,
              let me = s.members.last(where: { $0.memberID == AppData.meID && $0.leftDay == nil }) else { return }
        let d = store.snapshot
        var drafts: [RecordDraft] = []
        func add(_ name: String, _ kind: String, _ payload: Data) { drafts.append(RecordDraft(zone: c.myZone, name: name, kind: kind, payload: payload)) }
        add(SharedNames.link, SharedKind.link, SharedCodec.encode(StreakLinkPayload(streakID: id.uuidString, habitID: me.habitID,
                                                                                    name: displayName(), joinDay: me.joinDay,
                                                                                    timeZoneID: timeZone.identifier)))
        let days = Set((0..<Limits.heartbeatDays).map { today.adding(-$0) }.filter { $0 >= me.joinDay.adding(-3) })
        add(Names.heartbeat, Kind.heartbeat, SharedCodec.encode(HeartbeatPayload(days: days.sorted())))
        let saved = Set(d.savedDays[me.habitID.uuidString] ?? [])
        for r in d.results where r.memberID == AppData.meID && r.habitID == me.habitID && r.day >= me.joinDay {
            add(Names.result(r.habitID, r.day), Kind.result,
                SharedCodec.encode(ResultPayload(habitID: r.habitID, day: r.day, status: r.status, updatedAt: r.updatedAt,
                                                 timeZoneID: r.timeZoneID, settled: r.settled, saved: saved.contains(r.day))))
        }
        for day in saved where day >= me.joinDay && !d.results.contains(where: { $0.memberID == AppData.meID && $0.habitID == me.habitID && $0.day == day }) {
            add(Names.result(me.habitID, day), Kind.result,
                SharedCodec.encode(ResultPayload(habitID: me.habitID, day: day, status: .none, updatedAt: now(),
                                                 timeZoneID: timeZone.identifier, settled: false, saved: true)))
        }
        for e in d.exceptions where e.ownerID == nil && e.habitID == me.habitID && e.state == .approved && e.endDay >= me.joinDay {
            add(Names.exception(e.id), Kind.exception,
                SharedCodec.encode(ExceptionPayload(id: e.id, habitID: e.habitID, startDay: e.startDay, endDay: e.endDay,
                                                    reason: e.reason.rawValue, state: e.state.rawValue, note: e.shareNote ? e.note : nil)))
        }
        // Only what changed is sent.
        let existing = Dictionary(await backend.records(in: c.myZone).map { ($0.name, $0.payload) }, uniquingKeysWith: { a, _ in a })
        let changed = drafts.filter { existing[$0.name] != $0.payload }
        if !changed.isEmpty { try await backend.save(changed) }
    }

    /// Owner: the judged periods, so people who join later (and phones that judged differently) use the same history.
    func publishPeriods(_ id: UUID) async throws {
        guard let s = streak(id), let c = s.cloud, c.isOwner else { return }
        let payload = SharedCodec.encode(SharedRecordRules.payload(runs: s.ledger, streakID: id))
        let current = await backend.records(in: c.hubZone).first { $0.name == SharedNames.periods }?.payload
        if current != payload {
            try await backend.save([RecordDraft(zone: c.hubZone, name: SharedNames.periods, kind: SharedKind.periods, payload: payload)])
        }
    }

    // MARK: Importing the others

    /// Reads each person's zone (their own records only, validated) into member rows, results and breaks.
    func importOthers(_ id: UUID) async {
        guard let s = streak(id), let c = s.cloud else { return }
        let visible = Set(await backend.visibleZones())
        var members: [SharedStreakMember] = []
        var results: [DayResult] = []
        var exceptions: [StreakException] = []
        for e in c.roster where e.userID != c.myUserID && (e.state == .approved || e.state == .left || e.state == .removed) {
            let mid = Self.memberID(e.userID, joinDay: e.joinDay)
            let zone = memberZone(id, e.userID)
            // Keep what this phone already knew when their zone is gone (they left): their past days still count as theirs.
            let known = s.members.first { $0.memberID == mid }
            var habitID = known?.habitID ?? Self.noHabit
            var heartbeats: Set<LocalDay> = known?.heartbeatDays.union([e.joinDay]) ?? [e.joinDay]
            var tz = known?.timeZoneID ?? e.timeZoneID
            if visible.contains(zone) {
                let records = await backend.records(in: zone).filter { $0.creator == e.userID && $0.lastModifiedBy == e.userID }
                if let link = records.lazy.compactMap({ SharedRecordRules.link($0, memberZone: zone, streakID: id, createdDay: s.createdDay, today: self.today) }).first {
                    habitID = link.habitID
                    tz = link.timeZoneID
                }
                for rec in records {
                    switch rec.kind {
                    case Kind.heartbeat:
                        let days = (SharedCodec.decode(rec.payload) as HeartbeatPayload?)?.days ?? []
                        heartbeats.formUnion(days.filter { $0 <= today }.suffix(Limits.heartbeatDays))
                    case Kind.result where results.count < Limits.recordsPerZone:
                        if let p: ResultPayload = SharedCodec.decode(rec.payload), p.habitID == habitID,
                           Limits.plausibleDay(p.day, joinDay: e.joinDay, today: today), p.day >= e.joinDay {
                            let settled = p.settled && Limits.dayHasEnded(p.day, tzID: p.timeZoneID, now: now())
                            results.append(DayResult(memberID: mid, habitID: habitID, day: p.day, status: p.status, updatedAt: p.updatedAt,
                                                     timeZoneID: p.timeZoneID, settled: settled, saved: p.saved == true))
                        }
                    case Kind.exception where exceptions.count < 200:
                        if let p: ExceptionPayload = SharedCodec.decode(rec.payload), p.habitID == habitID,
                           let exc = p.validated(owner: mid, joinDay: e.joinDay, today: today, now: now()) { exceptions.append(exc) }
                    default: break
                    }
                }
            }
            let left: LocalDay? = (e.state == .left || e.state == .removed) ? (e.leftDay ?? today) : nil
            members.append(SharedStreakMember(memberID: mid, userID: e.userID, name: Limits.clean(e.name, max: 40), habitID: habitID,
                                              joinDay: e.joinDay, isCreator: e.userID == c.ownerUserID && s.createdDay >= e.joinDay.adding(-1),
                                              leftDay: left, timeZoneID: tz, heartbeatDays: heartbeats))
        }
        let ids = Set(members.map(\.memberID))
        store.update { d in
            guard let i = d.sharedStreaks.firstIndex(where: { $0.id == id }) else { return }
            let mine = d.sharedStreaks[i].members.filter { $0.memberID == AppData.meID }
            d.sharedStreaks[i].members = (mine + members).sorted { $0.joinDay < $1.joinDay || ($0.joinDay == $1.joinDay && $0.isCreator) }
            d.exceptions.removeAll { e in e.ownerID.map(ids.contains) ?? false }
            d.exceptions += exceptions
            var index: [ResultIndex.Key: Int] = [:]
            for (k, r) in d.results.enumerated() where ids.contains(r.memberID) { index[.init(memberID: r.memberID, habitID: r.habitID, day: r.day)] = k }
            for incoming in results {
                let key = ResultIndex.Key(memberID: incoming.memberID, habitID: incoming.habitID, day: incoming.day)
                if let k = index[key] { d.results[k] = ResultMerge.accept(incoming: incoming, existing: d.results[k], dayIsFinal: d.results[k].settled) }
                else { d.results.append(incoming) }
            }
        }
    }
}
