import CryptoKit
import Foundation

enum PublicSyncError: Error, Equatable {
    case noKeys            // this phone lacks a key it needs (lost-key path, plan V2.1)
    case inviteNotFound    // the link's invite is gone, reset, or not visible yet
    case notOwner
    case alreadyMember
    case full
    case declined
    case notMember          // P9: only someone in the streak can add a photo
    case photoGone          // P9: the photo expired, was deleted, or cannot be opened
    case deleteIncomplete   // some of my records could not be deleted yet; they are retried on each sync
    case alreadyAsked       // a request for this streak is already waiting
    case nameRequired       // a name (1 to 30 characters) is needed before asking to join or sharing
    case otherAccount       // this shared streak was made with a different iCloud account than the one signed in now
    case queued             // the post is saved on this phone and is sent by the next sync
    case successorOutdated  // the person who would take over a majority group still runs a build that cannot judge it
}

/// Plan B P3 (docs/PUBLIC_DB_PLAN.md V2): shared streaks over the CloudKit public database.
/// Owner: share -> invite record (join tag, signed, sealed with Kj) + signed hub + my member record. Joiner: open the
/// invite from the link -> a join request sealed to the owner -> Yes: the streak key wrapped to the joiner in the invite.
/// Everyone: reconcile reads the signed hub (pinned owner key, highest epoch) and each roster member's own record
/// (by creator), and imports them with the existing rules. Leave/end/remove/hand-off: P4. Rotation and link reset: P6.
final class PublicStreakSync {
    let store: PublicStore
    let local: LocalStore
    let keys: KeyStore
    let now: () -> Date
    let timeZone: TimeZone
    let displayName: () -> String
    /// P9: sealed photo bytes on this phone (pending uploads, cache).
    let photos: PhotoFiles
    /// When each streak's join requests were last listed (in memory). While a flood is seen, the listing backs off.
    var requestsListedAt: [UUID: Date] = [:]
    /// The visible "someone wants to join" push can be refused by Production (CKError 12). Then it is not asked again for this long,
    /// the error is logged once, and join requests still arrive by polling and by a silent push (see `readRequests`).
    var joinPushRetryAt: [UUID: Date] = [:]
    static let joinPushBackoff: TimeInterval = 6 * 3600
    /// A request that arrived while the visible push is refused: the app posts the local note itself (it was woken by the silent push
    /// or is opened). Set by the app; nil in tests.
    var joinRequestArrived: ((UUID) -> Void)?
    /// Feed F1: my milestone facts for one of my habits (set by the app; nil in tests that do not need them).
    var feedMarks: ((UUID) -> FeedMarks?)?
    /// Has the person chosen a valid name? (Set by the app; always true in tests that do not care.) Asked before sharing or asking to join.
    var nameReady: () -> Bool = { true }
    /// Feed comments of the other people, per streak and person. In memory only (the file is rewritten on every edit).
    var commentCache: [UUID: [UserID: [String: FeedComment]]] = [:]
    /// Nudges to me per streak: who nudged me and on which day. In memory only (rebuilt from their records on each read).
    var nudgeCache: [UUID: [UserID: LocalDay]] = [:]
    /// The lowest comments record name seen per person (what a report names so the developer can delete it).
    var commentRecordNames: [UUID: [UserID: String]] = [:]
    static let floodBackoff: TimeInterval = 600

    static let inviteCap = SharedStreakSharing.inviteCap
    /// Fetch-by-name bookkeeping (docs/FETCH_BY_NAME_PLAN.md). Memory only.
    var byName = ByNameState()
    /// True while a read that a person or a push started runs: the 10-minute limit for old-build people is skipped then.
    var skipMissingLimit = false
    static let resultsPublished = 60          // days of my own results in my record
    static let resultsPerMember = SharedStreakSharing.resultsPerMember
    static let exceptionsPerMember = SharedStreakSharing.exceptionsPerMember

    init(store: PublicStore, local: LocalStore, keys: KeyStore, now: @escaping () -> Date, timeZone: TimeZone,
         displayName: @escaping () -> String, photos: PhotoFiles = PhotoFiles()) {
        self.store = store; self.local = local; self.keys = keys; self.now = now; self.timeZone = timeZone; self.displayName = displayName
        self.photos = photos
    }

    /// When this phone switched to the 4 AM day (the model's cached copy; never read from the snapshot, which can be in the
    /// middle of an update). Nil: midnight days.
    var dayStartFrom: () -> Date? = { nil }
    var today: LocalDay { DayClock.day(for: now(), in: timeZone, startHour: DayClock.effectiveHour(now(), from: dayStartFrom())) }
    func streak(_ id: UUID) -> SharedStreak? { local.snapshot.sharedStreaks.first { $0.id == id } }
    func edit(_ id: UUID, _ change: (inout SharedStreak) -> Void) {
        local.update { d in if let i = d.sharedStreaks.firstIndex(where: { $0.id == id }) { change(&d.sharedStreaks[i]) } }
    }

    static func newRecordName() -> String { UUID().uuidString.lowercased() }
    static func keyID(_ signingKey: Data) -> String { JoinLink.b64url(signingKey) }

    // MARK: Keys

    func identity(_ id: UUID) throws -> StreakIdentity {
        guard let data = keys.get(KeyAccount.identity(id)) else { throw PublicSyncError.noKeys }
        return try StreakIdentity(stored: data)
    }

    func streakKey(_ id: UUID, generation: Int) throws -> StreakKey {
        guard let raw = keys.get(KeyAccount.streakKey(id, generation: generation)), raw.count == 32 else { throw PublicSyncError.noKeys }
        return StreakKey(raw: raw, generation: generation)
    }

    func inviteSecret(_ id: UUID) throws -> InviteSecret {
        guard let raw = keys.get(KeyAccount.invite(id)), raw.count == 32 else { throw PublicSyncError.noKeys }
        return InviteSecret(raw: raw)
    }

    /// The link to send (owner only).
    func link(_ id: UUID) throws -> JoinLink {
        guard let p = streak(id)?.pub, p.isOwner else { throw PublicSyncError.notOwner }
        return JoinLink(secret: try inviteSecret(id), ownerSigningKey: try identity(id).signingPublic, ownerUserID: p.ownerUserID)
    }

    // MARK: Share (owner)

    /// Puts a local shared streak (I made it) on the public DB. Local state changes only after every record is saved.
    func share(_ id: UUID) async throws {
        guard let s = streak(id), s.pub == nil, let me0 = s.members.first(where: { $0.memberID == AppData.meID }) else { return }
        guard nameReady() else { throw PublicSyncError.nameRequired }
        let me = try await cloudStep(.account) { try await store.currentUser() }
        let ident = StreakIdentity.random(), k = StreakKey.random(generation: 1), kj = InviteSecret.random()
        try keys.set(ident.stored, for: KeyAccount.identity(id))
        try keys.set(k.raw, for: KeyAccount.streakKey(id, generation: 1))
        try keys.set(kj.raw, for: KeyAccount.invite(id))
        let mine = PublicMember(userID: me, name: displayName(), signingKey: ident.signingPublic, agreementKey: ident.agreementPublic,
                                state: .approved, joinedAt: now(), joinDay: me0.joinDay, timeZoneID: timeZone.identifier)
        var pub = PublicShare(myUserID: me, ownerUserID: me, ownerSigningKey: ident.signingPublic, joinTag: kj.joinTag,
                              joinState: .joined, roster: [mine], myRecordName: Self.newRecordName(),
                              hubRecordName: Self.newRecordName(), inviteRecordName: Self.newRecordName())
        pub.requestTag = kj.requestTag
        var shared = s
        shared.creatorUserID = me
        shared.pub = pub
        try await cloudStep(.publicSave) { try await writeInvite(shared, pub: &pub) }
        try await cloudStep(.publicSave) { try await writeHub(shared, pub: &pub) }
        shared.pub = pub
        edit(id) { st in
            st.creatorUserID = me
            st.pub = pub
            if let i = st.members.firstIndex(where: { $0.memberID == AppData.meID }) { st.members[i].userID = me }
        }
        try await cloudStep(.publish) { try await publishMine(id) }
        await subscribeData(k)
        await subscribeLogged(tag: kj.requestTag, alert: .joinRequest)      // a visible push when someone asks to join
    }

    func writeInvite(_ s: SharedStreak, pub: inout PublicShare) async throws {
        let ident = try identity(s.id), kj = try inviteSecret(s.id), k = try streakKey(s.id, generation: pub.generation)
        guard let name = pub.inviteRecordName else { return }
        var wraps: [String: Data] = [:]
        for m in pub.roster where m.state == .approved && m.userID != pub.myUserID {
            wraps[Self.keyID(m.signingKey)] = try SealedToKey.wrap(k, for: m.agreementKey, streak: s.id)
        }
        let payload = InvitePayload(streakID: s.id.uuidString, goal: SharedRecordRules.payload(s, owner: pub.ownerUserID),
                                    ownerAgreementKey: ident.agreementPublic, ownerName: displayName(), wraps: wraps,
                                    declined: pub.declined.map(Self.keyID))
        pub.inviteEpoch += 1
        let ctx = BoxContext(tag: kj.joinTag, recordName: name, kind: PublicEnvelope.invite, generation: 0, epoch: pub.inviteEpoch)
        let sealed = try Box.seal(try SharedCodec.encodeStrict(payload), key: kj.encKey, context: ctx)
        let env = try SignedEnvelope.sign(sealed: sealed, tag: kj.joinTag, generation: 0, epoch: pub.inviteEpoch, by: ident)
        try await store.save(recordName: name, tag: kj.joinTag,
                             box: try SharedCodec.encodeStrict(PublicEnvelope(k: PublicEnvelope.invite, body: try env.encoded())))
    }

    func writeHub(_ s: SharedStreak, pub: inout PublicShare, successor: PublicMember? = nil,
                  next: (generation: Int, wraps: [String: Data])? = nil) async throws {
        let ident = try identity(s.id), k = try streakKey(s.id, generation: pub.generation)
        guard let name = pub.hubRecordName else { return }
        var wraps: [String: Data] = [:]
        for m in pub.roster where m.state == .approved { wraps[Self.keyID(m.signingKey)] = try SealedToKey.wrap(k, for: m.agreementKey, streak: s.id) }
        let payload = HubPayload(streakID: s.id.uuidString, goal: SharedRecordRules.payload(s, owner: pub.ownerUserID), roster: pub.roster,
                                 periods: SharedRecordRules.payload(runs: s.ledger, streakID: s.id), wraps: wraps,
                                 successorKey: successor?.signingKey, successorUserID: successor?.userID,
                                 nextGeneration: next?.generation, nextWraps: next?.wraps ?? [:],
                                 keyChain: keyChain(s.id, pub: pub, key: k),
                                 closedAt: pub.hubClosedAt.isEmpty ? nil : Dictionary(uniqueKeysWithValues: pub.hubClosedAt.map { ("\($0.key)", $0.value) }))
        // A phone restored from an older backup must not write an epoch readers already have (code review #8).
        if let mine = try? await store.query(tag: k.tag, creator: pub.myUserID),
           let top = newestSigned(mine, kind: PublicEnvelope.hub, tag: k.tag, signer: ident.signingPublic, minEpoch: 0) {
            pub.epoch = max(pub.epoch, top.0.epoch)
        }
        pub.epoch += 1
        let ctx = BoxContext(tag: k.tag, recordName: name, kind: PublicEnvelope.hub, generation: k.generation, epoch: pub.epoch)
        let sealed = try Box.seal(try SharedCodec.encodeStrict(payload), key: k.encKey, context: ctx)
        let env = try SignedEnvelope.sign(sealed: sealed, tag: k.tag, generation: k.generation, epoch: pub.epoch, by: ident)
        try await store.save(recordName: name, tag: k.tag,
                             box: try SharedCodec.encodeStrict(PublicEnvelope(k: PublicEnvelope.hub, body: try env.encoded())))
        pub.hubNames[k.generation] = name
    }

    // MARK: Join (link holder)

    /// How far the fallback search goes when the owner's invite is not found by creator (names only).
    static let inviteScanPages = 10
    /// Join requests: names-only listing depth, boxes fetched at most, and the size a real request box stays under.
    static let requestPages = 10
    static let requestCandidates = 50
    static let maxRequestBox = 8192

    /// Opens the invite the link points to. Shows only what the owner put in it (name, emoji, schedule).
    /// Found by join tag + the owner's creator ID from the link (a flood cannot hide it), else page by page.
    func openInvite(_ link: JoinLink) async throws -> PendingPublicJoin {
        guard !link.ownerUserID.isEmpty else { throw PublicSyncError.inviteNotFound }    // code review #10
        var boxes = try await cloudStep(.publicCreatorQuery) { try await store.query(tag: link.secret.joinTag, creator: link.ownerUserID) }
        if !boxes.contains(where: { $0.creator == link.ownerUserID }) {
            // Fallback (lag in the creator index): names only, then the owner's few records by name. Never junk boxes.
            let names = try await cloudStep(.publicQuery) { try await store.names(tag: link.secret.joinTag, maxPages: Self.inviteScanPages) }
            let mine = names.filter { $0.creator == link.ownerUserID }.prefix(10).map(\.recordName)
            boxes += try await store.fetch(recordNames: Array(mine), withPhoto: false)
        }
        var best: (env: SignedEnvelope, box: PublicBox)?
        for b in boxes {
            guard b.creator == link.ownerUserID,
                  let outer: PublicEnvelope = SharedCodec.decode(b.box), outer.k == PublicEnvelope.invite,
                  let env = try? SignedEnvelope.decode(outer.body),
                  env.isValid(tag: link.secret.joinTag, expectedSigner: link.ownerSigningKey) else { continue }
            if best == nil || env.epoch > best!.env.epoch { best = (env, b) }
        }
        guard let best else { throw PublicSyncError.inviteNotFound }
        let ctx = BoxContext(tag: link.secret.joinTag, recordName: best.box.recordName, kind: PublicEnvelope.invite, generation: 0, epoch: best.env.epoch)
        guard let plain = try? Box.open(best.env.sealed, key: link.secret.encKey, context: ctx),
              let p: InvitePayload = SharedCodec.decode(plain), let sid = UUID(uuidString: p.streakID),
              let goal = SharedRecordRules.goal(p.goal, streakID: sid), p.ownerAgreementKey.count == 32 else { throw PublicSyncError.inviteNotFound }
        if streak(sid)?.pub?.joinState == .joined { throw PublicSyncError.alreadyMember }
        let owner = Limits.clean(p.ownerName, max: 40)
        return PendingPublicJoin(streakID: sid, goal: goal.goal, createdDay: goal.createdDay, ownerUserID: best.box.creator,
                                 ownerAgreementKey: p.ownerAgreementKey, ownerName: owner.isEmpty ? tr("Friend") : owner, link: link)
    }

    /// Asks the owner to let me in, with the habit I picked. Nothing of the streak is readable until they say Yes.
    func requestJoin(_ p: PendingPublicJoin, habit: UUID) async throws {
        // A request already waiting, a leave in progress or being in: never overwrite its keys (code review #11).
        // An old copy (declined, removed, ended) is cleaned up first, its records queued for deletion.
        if let old = streak(p.streakID)?.pub {
            switch old.joinState {
            case .requested, .leaving: throw PublicSyncError.alreadyAsked
            case .joined: throw PublicSyncError.alreadyMember
            case .declined, .removed, .ended: await cleanUpMine(p.streakID, keepCopy: false)
            }
        }
        guard nameReady() else { throw PublicSyncError.nameRequired }
        let me = try await cloudStep(.account) { try await store.currentUser() }
        let ident = StreakIdentity.random()
        let joinDay = today
        let request = JoinRequestPayload(streakID: p.streakID.uuidString, name: displayName(), signingKey: ident.signingPublic,
                                         agreementKey: ident.agreementPublic, joinDay: joinDay, timeZoneID: timeZone.identifier)
        let joinTag = p.link.secret.joinTag, requestTag = p.link.secret.requestTag
        let recordName = Self.newRecordName()
        let sealed = try SealedToKey.seal(try SharedCodec.encodeStrict(request), to: p.ownerAgreementKey, purpose: "join|\(requestTag)|\(recordName)")
        let env = try SignedEnvelope.sign(sealed: sealed, tag: requestTag, generation: 0, epoch: 0, by: ident)
        // The two answer alerts first, so even a very fast answer reaches this phone (docs/NOTIFY_JOIN_PLAN.md 3.1).
        let answers = AnswerTags.make(mine: ident.agreement, theirs: p.ownerAgreementKey, request: recordName)
        if let answers {
            await subscribeLogged(tag: answers.yes, alert: .accepted)
            await subscribeLogged(tag: answers.no, alert: .declined)
        }
        let box = try SharedCodec.encodeStrict(PublicEnvelope(k: PublicEnvelope.request, body: try env.encoded()))
        // Keys and the waiting state are written BEFORE the request goes out (review 1.12): if the app is killed in between,
        // the next launch sends the saved request again (`resumeRequest`) instead of losing the keys. A failed save is rolled back.
        try keys.set(ident.stored, for: KeyAccount.identity(p.streakID))
        try keys.set(p.link.secret.raw, for: KeyAccount.invite(p.streakID))
        let member = SharedStreakMember(memberID: AppData.meID, userID: me, name: displayName(), habitID: habit, joinDay: joinDay,
                                        timeZoneID: timeZone.identifier, heartbeatDays: [joinDay])
        var s = SharedStreak(id: p.streakID, goal: p.goal, members: [member], createdDay: p.createdDay)
        s.pub = PublicShare(myUserID: me, ownerUserID: p.ownerUserID, ownerSigningKey: p.link.ownerSigningKey, ownerName: p.ownerName,
                            joinTag: joinTag,
                            joinState: .requested, myRecordName: Self.newRecordName(), requestRecordName: recordName)
        s.pub?.requestedAt = now()
        s.pub?.answerTags = answers.map { [$0.yes, $0.no] } ?? []
        s.pub?.requestTag = requestTag
        s.pub?.pendingRequest = box
        let previous = local.snapshot.sharedStreaks.first { $0.id == p.streakID }
        local.update { d in
            d.sharedStreaks.removeAll { $0.id == p.streakID }            // an old copy from an earlier stay
            d.sharedStreaks.append(s)
        }
        do {
            try await cloudStep(.publicSave) { try await store.save(recordName: recordName, tag: requestTag, box: box) }
        } catch {
            local.update { d in
                d.sharedStreaks.removeAll { $0.id == p.streakID }
                if let previous { d.sharedStreaks.append(previous) }
            }
            deleteKeys(p.streakID)
            throw error
        }
        edit(p.streakID) { $0.pub?.pendingRequest = nil }
        await subscribeLogged(tag: joinTag)
    }

    /// A request saved locally but never sent (the app was killed or the phone was offline at that moment): send it now.
    private func resumeRequest(_ id: UUID) async {
        guard let pub = streak(id)?.pub, pub.joinState == .requested, let box = pub.pendingRequest,
              let tag = pub.requestTag, let name = pub.requestRecordName else { return }
        if (try? await store.save(recordName: name, tag: tag, box: box)) != nil { edit(id) { $0.pub?.pendingRequest = nil } }
    }

    // MARK: Owner: Yes / No

    func answer(_ id: UUID, request userID: UserID, yes: Bool) async throws {
        guard let s = streak(id), var pub = s.pub, pub.isOwner else { throw PublicSyncError.notOwner }
        guard let r = pub.requests.first(where: { $0.userID == userID }) else { return }
        if yes {
            let active = pub.roster.filter { $0.state == .approved }.count
            guard active < Self.inviteCap + 1 else { throw PublicSyncError.full }       // the owner plus 19
            let stint = (pub.roster.filter { $0.userID == userID }.map(\.stint).max() ?? -1) + 1
            // They count from the day they asked. If the owner answers after that period has ended, from the owner's
            // today instead, so a finished period is never rewritten. Both phones read this day from the hub.
            var joinDay = r.joinDay
            if let p = SharedStreakPeriods.period(containing: joinDay, goal: s.goal), p.end < today { joinDay = today }
            else if SharedStreakPeriods.period(containing: joinDay, goal: s.goal) == nil, joinDay < today { joinDay = today }
            pub.roster.removeAll { $0.userID == userID && $0.state == .approved }
            pub.roster.append(PublicMember(userID: userID, name: NameRule.display(r.name), signingKey: r.signingKey,
                                           agreementKey: r.agreementKey, state: .approved, joinedAt: now(), joinDay: joinDay,
                                           timeZoneID: TimeZone(identifier: r.timeZoneID) != nil ? r.timeZoneID : "UTC", stint: stint))
            try await cloudStep(.saveHubRecords) { try await writeHub(s, pub: &pub) }
        } else {
            pub.declined.append(r.signingKey)
        }
        pub.requests.removeAll { $0.userID == userID }
        try await cloudStep(.publicSave) { try await writeInvite(s, pub: &pub) }       // carries the wrap (Yes) or the No
        await writeAnswerSignal(id, pub: &pub, request: r, yes: yes)                        // after the invite: the push is only a signal
        let final = pub
        edit(id) { $0.pub = final }
        try await reconcile(id)
    }

    // MARK: Reconcile

    @discardableResult
    /// `first`: the groups that just changed here (my check-in) or that a push named: done before the others, so a check-in
    /// reaches its group (and a friend's reaches me) without waiting behind every other group.
    func reconcileAll(first: Set<UUID> = []) async -> [UUID: Error] {
        await flushDeletes()
        var failures: [UUID: Error] = [:]
        let signedIn = try? await store.currentUser()
        let all = local.snapshot.sharedStreaks.filter { $0.pub != nil }
        for s in all.filter({ first.contains($0.id) }) + all.filter({ !first.contains($0.id) }) {
            // Another iCloud account is signed in: nothing of this streak is read or written under it (no cross-account leak).
            if let signedIn, let mine = s.pub?.myUserID, mine != signedIn {
                otherAccountStreaks.insert(s.id)
                failures[s.id] = PublicSyncError.otherAccount
                continue
            }
            otherAccountStreaks.remove(s.id)
            do { try await reconcile(s.id) } catch {
                failures[s.id] = error; DebugErrorLog.record(error); noteRequestCheckFailed(s.id, error)
                if Self.isRateLimit(error) { break }                // the server said slow down: no more streaks this round
            }
        }
        return failures
    }

    /// One subscription on its own: a failure is written to the debug report (which one, what the server said) and never
    /// stops the others or the sync.
    func subscribeLogged(tag: String, alert: PushAlert? = nil, kind: String? = nil) async {
        let name = kind ?? alert?.rawValue ?? "member"
        do { try await store.subscribe(tag: tag, alert: alert); PushLog.note(name, ok: true) }
        catch { PushLog.note(name, ok: false, message: DebugReport.describe(error)); DebugErrorLog.record(error) }
    }

    /// Silent pushes for everything that changes in one streak: members (check-ins), likes, comments and photos/notes, so a
    /// heart arrives in seconds too. Each is saved on its own and logged. With many streaks only the member tag is kept
    /// (CloudKit's per-user subscription limit is not published; shortcut: raise it when Apple publishes the number).
    static let dataSubscriptionStreaks = 8
    func subscribeData(_ k: StreakKey) async {
        await subscribeLogged(tag: k.tag, kind: "member")
        guard local.snapshot.sharedStreaks.filter({ $0.pub != nil }).count <= Self.dataSubscriptionStreaks else { return }
        await subscribeLogged(tag: k.reactTag, kind: "react")
        await subscribeLogged(tag: k.commentTag, kind: "comment")
        await subscribeLogged(tag: k.photoTag, kind: "photo")
    }
    /// The groups a silent push is about ("ss-<tag>" for member, react, comment and photo tags).
    func streakIDs(forSubscription sid: String) -> Set<UUID> {
        guard sid.hasPrefix("ss-") else { return [] }
        let tag = String(sid.dropFirst(3))
        var out = Set<UUID>()
        for s in local.snapshot.sharedStreaks {
            guard let pub = s.pub, let k = try? streakKey(s.id, generation: pub.generation) else { continue }
            if [k.tag, k.reactTag, k.commentTag, k.photoTag].contains(tag) { out.insert(s.id) }
        }
        return out
    }

    /// After a post: my member record (which lists the post) goes out now, not with the next sync round.
    func publishNow(_ id: UUID) async {
        guard streak(id)?.pub?.joinState == .joined else { return }
        try? await cloudStep(.publish) { try await publishMine(id) }
    }

    func unsubscribeData(_ k: StreakKey) async {
        for tag in [k.tag, k.reactTag, k.commentTag, k.photoTag] { try? await store.unsubscribe(tag: tag) }
    }
    /// Streaks whose data subscriptions were (re)sent in this run: older streaks get the new ones on their next sync.
    var dataSubscribed: Set<UUID> = []

    static func isRateLimit(_ e: Error) -> Bool {
        if let s = e as? StepFailure { return isRateLimit(s.error) }
        return (e as? BackendError) == .rateLimited
    }

    /// Streaks whose iCloud account is not the one signed in now. They stay on this phone and do not sync.
    var otherAccountStreaks: Set<UUID> = []

    func reconcile(_ id: UUID) async throws {
        guard let pub = streak(id)?.pub else { return }
        if let signedIn = try? await store.currentUser(), pub.myUserID != signedIn {
            otherAccountStreaks.insert(id)
            throw PublicSyncError.otherAccount
        }
        switch pub.joinState {
        case .requested: try await checkAnswer(id)
        case .leaving: try await finishLeaving(id); return
        case .ended: if pub.isOwner { try await ownerAfterEnd(id) }; return
        case .declined, .removed: return
        case .joined: break
        }
        guard streak(id)?.pub?.joinState == .joined else { return }
        if dataSubscribed.insert(id).inserted, let pub = streak(id)?.pub, let k = try? streakKey(id, generation: pub.generation) { await subscribeData(k) }
        try await readHub(id)
        guard let now = streak(id)?.pub, now.joinState == .joined else { return }   // removed, ended or handed over while reading
        if now.isOwner { try await readRequests(id) }
        await syncMyPhotos(id)
        try await cloudStep(.publish) { try await publishMine(id) }
        try? await saveReactions(id)                              // unsent likes, or my record moving to a new key
        try? await saveComments(id)                               // unsent comments, or my record moving to a new key
        let leavers = try await importOthers(id)
        if streak(id)?.pub?.isOwner == true {
            if !leavers.isEmpty { try await recordLeavers(id, leavers) }
            // D1: my groups switch to the majority rule from the next period (and the written rule flips on that day).
            let day = today
            if let g = streak(id)?.goal.migrated(today: day) { edit(id) { $0.goal = g } }
            try await publishHubIfChanged(id)
            await pruneHubs(id)
        }
    }

    /// Joiner: the owner's answer is in the invite record (signed by the pinned owner key).
    private func checkAnswer(_ id: UUID) async throws {
        guard let pub = streak(id)?.pub else { return }
        let ident = try identity(id), kj = try inviteSecret(id)
        await resumeRequest(id)
        // The answer alerts are re-sent on every check while the request waits (a lost one is retried, "already there" is fine).
        for (tag, alert) in zip(pub.answerTags, [PushAlert.accepted, .declined]) { await subscribeLogged(tag: tag, alert: alert) }
        let boxes = try await store.query(tag: kj.joinTag, creator: pub.ownerUserID)
        guard let found = newestSigned(boxes, kind: PublicEnvelope.invite, tag: kj.joinTag, signer: pub.ownerSigningKey, minEpoch: 0) else {
            // The invite is gone (ended, link reset) or not visible yet. A request never waits forever (code review #12):
            // 7 days with no invite, or 30 days in all, and it ends as "not let in"; my request record goes.
            let t = now()
            let since = pub.inviteMissingSince ?? t
            if pub.inviteMissingSince == nil { edit(id) { $0.pub?.inviteMissingSince = t } }
            if t.timeIntervalSince(since) >= Self.requestNoInvite || t.timeIntervalSince(pub.requestedAt ?? t) >= Self.requestLife { await giveUp(id) }
            else { noteCheck(id, "The owner's invite is not visible yet.", listed: boxes.count) }
            return
        }
        if pub.inviteMissingSince != nil { edit(id) { $0.pub?.inviteMissingSince = nil } }
        if now().timeIntervalSince(pub.requestedAt ?? now()) >= Self.requestLife { await giveUp(id); return }
        let (env, box) = found
        guard let plain = try? Box.open(env.sealed, key: kj.encKey,
                                        context: BoxContext(tag: kj.joinTag, recordName: box.recordName, kind: PublicEnvelope.invite,
                                                            generation: 0, epoch: env.epoch)),
              let p: InvitePayload = SharedCodec.decode(plain) else {
            noteCheck(id, "The owner's invite could not be opened (wrong link or version).", listed: boxes.count)
            return                                                                // try again later
        }
        let me = Self.keyID(ident.signingPublic)
        if p.declined.contains(me) {
            if let r = pub.requestRecordName { try? await store.delete(recordName: r) }    // a dead record: mine to delete
            await dropAnswerSubscriptions(id)
            edit(id) { $0.pub?.joinState = .declined; $0.pub?.requestRecordName = nil }
            return
        }
        guard let wrapped = p.wraps[me] else {
            noteCheck(id, "The owner has not answered yet.", listed: boxes.count); return
        }
        guard let k = try? SealedToKey.unwrap(wrapped, with: ident.agreement, streak: id) else {
            noteCheck(id, "The owner's Yes could not be opened (key or version mismatch).", listed: boxes.count); return
        }
        try keys.set(k.raw, for: KeyAccount.streakKey(id, generation: k.generation))
        if let r = pub.requestRecordName { try? await store.delete(recordName: r) }
        await dropAnswerSubscriptions(id)
        edit(id) { $0.pub?.joinState = .joined; $0.pub?.generation = k.generation; $0.pub?.requestRecordName = nil }
        await subscribeData(k)
    }

    /// Joiner: stop listening for the answer (it came, or the request ended).
    func dropAnswerSubscriptions(_ id: UUID) async {
        guard let tags = streak(id)?.pub?.answerTags, !tags.isEmpty else { return }
        for (tag, alert) in zip(tags, [PushAlert.accepted, .declined]) { try? await store.unsubscribe(tag: tag, alert: alert) }
        // The tags stay (a tap on the push is matched to this streak by them); unsubscribing again later is harmless.
    }

    /// Owner: after the invite carries the answer, one tiny record under the answer tag only this joiner can compute.
    /// It is only a signal for the alert (the joiner reads the real answer from the invite), so nothing is sealed in it.
    /// A failed save is not an error: the joiner still finds the answer by polling.
    func writeAnswerSignal(_ id: UUID, pub: inout PublicShare, request r: PublicJoinRequest, yes: Bool) async {
        guard let ident = try? identity(id),
              let tags = AnswerTags.make(mine: ident.agreement, theirs: r.agreementKey, request: r.recordName) else { return }
        let tag = yes ? tags.yes : tags.no
        let name = AnswerTags.recordName(tag)
        guard let box = try? SharedCodec.encodeStrict(PublicEnvelope(k: PublicEnvelope.answer, body: Data())),
              (try? await store.save(recordName: name, tag: tag, box: box)) != nil else { return }
        pub.answerRecords.removeAll { $0 == name }
        pub.answerRecords.append(name)
        if pub.answerRecords.count > Self.maxAnswerRecords { pub.answerRecords.removeFirst(pub.answerRecords.count - Self.maxAnswerRecords) }
    }

    /// Everything that listens for join requests or answers (silent, request alert, answer alerts) goes.
    func dropJoinSubscriptions(_ pub: PublicShare) async {
        try? await store.unsubscribe(tag: pub.joinTag)
        if let t = pub.requestTag { try? await store.unsubscribe(tag: t, alert: .joinRequest) }
        for (tag, alert) in zip(pub.answerTags, [PushAlert.accepted, .declined]) { try? await store.unsubscribe(tag: tag, alert: alert) }
    }

    static let maxAnswerRecords = 50
    static let requestNoInvite: TimeInterval = 7 * 86_400
    static let requestLife: TimeInterval = 30 * 86_400

    private func giveUp(_ id: UUID) async {
        await dropAnswerSubscriptions(id)
        if let r = streak(id)?.pub?.requestRecordName { queueDeletes([r]) }
        edit(id) { $0.pub?.joinState = .declined; $0.pub?.requestRecordName = nil }
    }

    func newestSigned(_ boxes: [PublicBox], kind: String, tag: String, signer: Data, minEpoch: Int) -> (SignedEnvelope, PublicBox)? {
        var best: (SignedEnvelope, PublicBox)?
        for b in boxes {
            guard let outer: PublicEnvelope = SharedCodec.decode(b.box), outer.k == kind,
                  let env = try? SignedEnvelope.decode(outer.body), env.epoch >= minEpoch,
                  env.isValid(tag: tag, expectedSigner: signer) else { continue }
            if best == nil || env.epoch > best!.0.epoch { best = (env, b) }
        }
        return best
    }

    /// The signed hub: only the pinned owner key, only the owner's records, only a newer-or-equal epoch. Applies the
    /// roster, goal and periods, and the owner's signed decisions about me (removed, ended, hand-off). When the owner's
    /// hub is missing or 30 days quiet (server date), the one deterministic successor may take over (plan V2.1).
    private func readHub(_ id: UUID) async throws {
        guard let s = streak(id), let pub = s.pub else { return }
        let k = try streakKey(id, generation: pub.generation)
        let boxes = try await cloudStep(.publicQuery) { try await store.query(tag: k.tag, creator: pub.ownerUserID) }
        let hasOwnerHub = boxes.contains { b in b.creator == pub.ownerUserID && (SharedCodec.decode(b.box) as PublicEnvelope?)?.k == PublicEnvelope.hub }
        let found = newestSigned(boxes, kind: PublicEnvelope.hub, tag: k.tag, signer: pub.ownerSigningKey, minEpoch: pub.epoch)
        if pub.isOwner { try await checkReplaced(id); return }   // the owner is the authority, unless someone took over
        if let found, let hub = openHub(found, key: k, id: id) {
            if pub.hubMissingSince != nil { edit(id) { $0.pub?.hubMissingSince = nil } }
            apply(hub, epoch: found.0.epoch, to: id)
            absorbKeyChain(id, hub, key: k)
            try await afterHub(id, hub)
            // A closed generation (P6): move to the next key and read its hub. Each step raises the generation.
            if hub.nextGeneration != nil {
                if try await moveToNextGeneration(id, hub) { try await readHub(id) }
                return
            }
            if Self.isQuiet(found.1, now: now()) { try await considerTakeover(id, ownerHubMissing: false) }
        } else if !hasOwnerHub, pub.epoch > 0,
                  pub.generationMovedAt.map({ now().timeIntervalSince($0) >= Self.movedGrace }) ?? true {
            // Missing: lag, or the old owner deleted it after a hand-off. Only a hub signed by the deterministic
            // successor can move us on; a lag alone changes nothing.
            try await considerTakeover(id, ownerHubMissing: true)
        }
    }

    /// Right after a key change, a missing hub is lag for this long before the takeover check may run.
    static let movedGrace: TimeInterval = 3600
    /// The successor takes over a missing hub only after it has been missing this long, over at least two syncs.
    static let missingBeforeTakeover: TimeInterval = 24 * 3600
    /// How often an owner checks whether the successor took over (code review #6).
    static let replacedCheckEvery: TimeInterval = 6 * 3600

    /// Owner: did the deterministic successor take over (I was quiet 30 days, or my hub looked missing)? If their
    /// roster-signed hub has a higher epoch, follow it: pin them, drop owner mode, delete my now-dead invite.
    private func checkReplaced(_ id: UUID) async throws {
        guard let pub = streak(id)?.pub, pub.isOwner,
              let next = Self.successor(pub.roster, excluding: [pub.myUserID]) else { return }
        if let last = pub.replacedCheckedAt, now().timeIntervalSince(last) < Self.replacedCheckEvery { return }
        edit(id) { $0.pub?.replacedCheckedAt = self.now() }
        let k = try streakKey(id, generation: pub.generation)
        let boxes = try await store.query(tag: k.tag, creator: next.userID)
        guard let found = newestSigned(boxes, kind: PublicEnvelope.hub, tag: k.tag, signer: next.signingKey, minEpoch: pub.epoch + 1),
              let hub = openHub(found, key: k, id: id) else { return }
        if let invite = pub.inviteRecordName { queueDeletes([invite]) }
        if let hubName = pub.hubRecordName { queueDeletes([hubName]) }
        await dropJoinSubscriptions(pub)
        edit(id) { st in
            st.pub?.ownerUserID = next.userID
            st.pub?.ownerSigningKey = next.signingKey
            st.pub?.inviteRecordName = nil
            st.pub?.hubRecordName = nil
            st.pub?.requests = []
        }
        apply(hub, epoch: found.0.epoch, to: id)
        try await afterHub(id, hub)
        await flushDeletes()
    }

    static func isQuiet(_ box: PublicBox, now: Date) -> Bool {
        now.timeIntervalSince(box.modifiedAt) >= SharedStreakSharing.abandonAfter
    }

    func openHub(_ found: (SignedEnvelope, PublicBox), key k: StreakKey, id: UUID) -> HubPayload? {
        let (env, box) = found
        guard env.generation == k.generation,
              let plain = try? Box.open(env.sealed, key: k.encKey,
                                        context: BoxContext(tag: k.tag, recordName: box.recordName, kind: PublicEnvelope.hub,
                                                            generation: env.generation, epoch: env.epoch)),
              let hub: HubPayload = SharedCodec.decode(plain), hub.streakID == id.uuidString else { return nil }
        return hub
    }

    func apply(_ hub: HubPayload, epoch: Int, to id: UUID) {
        let goal = SharedRecordRules.goal(hub.goal, streakID: id)
        let runs = SharedRecordRules.runs(hub.periods, streakID: id)
        let roster = Array(hub.roster.prefix(Self.inviteCap + 1 + 20))                    // bounded even if the owner misbehaves
        let closed = (hub.closedAt ?? [:]).compactMap { k, v in Int(k).map { ($0, v) } }
        edit(id) { st in
            st.pub?.epoch = epoch
            st.pub?.roster = roster
            for (g, at) in closed where st.pub?.hubClosedAt[g] == nil { st.pub?.hubClosedAt[g] = at }   // a new owner can build the key chain
            if let goal {
                st.unsupported = goal.unsupported
                st.goal.name = goal.goal.name
                st.goal.emoji = goal.goal.emoji
                st.goal.targetChanges = goal.goal.targetChanges
                // D1: the rule and its switches come from the owner too (they used to stay as this phone first saw them).
                // The owner keeps its own: a lagging read of its older hub must never undo a switch it already made.
                if st.pub?.isOwner != true {
                    st.goal.rule = goal.goal.rule
                    st.goal.ruleRaw = goal.goal.ruleRaw
                    st.goal.ruleChanges = goal.goal.ruleChanges
                }
                st.endedDay = goal.endedDay
                if let c = goal.creatorUserID { st.creatorUserID = c }
            }
            st.ownerLedger = runs
            // My join day is the one the owner wrote (a late Yes moves it to the owner's day).
            if let me = st.pub?.myUserID, st.pub?.isOwner == false,
               let e = roster.last(where: { $0.userID == me && $0.state == .approved }),
               let i = st.members.lastIndex(where: { $0.memberID == AppData.meID && $0.leftDay == nil }), st.members[i].joinDay != e.joinDay {
                st.members[i].joinDay = e.joinDay
                st.members[i].heartbeatDays.insert(e.joinDay)
            }
        }
    }

    /// Owner: open the join requests (sealed to me, self-signed by the joiner), one per person, newest first.
    private func readRequests(_ id: UUID) async throws {
        guard let pub = streak(id)?.pub, pub.isOwner else { return }
        // Rate limit under a flood (code review #4): at most one listing per 10 minutes while the last one hit the cap.
        if pub.requestsFlooded, let last = requestsListedAt[id], now().timeIntervalSince(last) < Self.floodBackoff { return }
        requestsListedAt[id] = now()
        // The push subscription is re-sent every check ("already there" is fine): one lost at share time (for example before
        // the Production schema existed) was never retried, and nothing said so.
        var pushError: String? = nil
        let reqTag = pub.requestTag ?? (try? inviteSecret(id))?.requestTag
        if let reqTag {
            if pub.requestTag == nil { edit(id) { $0.pub?.requestTag = reqTag } }
            if let retry = joinPushRetryAt[id], now() < retry {
                pushError = pub.requestCheck?.push                       // refused a short while ago: do not ask on every sync
            } else {
                do {
                    try await store.subscribe(tag: reqTag, alert: .joinRequest)
                    joinPushRetryAt[id] = nil
                } catch {
                    pushError = "\(error)"
                    if joinPushRetryAt[id] == nil { DebugErrorLog.record(error) }              // logged once per back-off window
                    joinPushRetryAt[id] = now().addingTimeInterval(Self.joinPushBackoff)
                    // The same silent subscription the check-ins use works in Production: it wakes the app, which finds the request.
                    try? await store.subscribe(tag: reqTag, alert: nil)
                }
            }
        }
        defer { if let pushError { edit(id) { $0.pub?.requestCheck?.push = pushError } } }
        let ident = try identity(id)
        // Names only first (a flood of big junk records costs little), then at most `requestCandidates` boxes by name,
        // the newest per person, never people already in (code review #4).
        guard let reqTag else { return }
        let listing = try await store.names(tag: reqTag, maxPages: Self.requestPages)
        let inside = Set(pub.roster.filter { $0.state == .approved }.map(\.userID))
        var newest: [UserID: PublicBox] = [:]
        for b in listing where b.creator != pub.myUserID && !inside.contains(b.creator) {
            if let old = newest[b.creator], old.modifiedAt >= b.modifiedAt { continue }
            newest[b.creator] = b
        }
        let candidates = newest.values.sorted { $0.modifiedAt > $1.modifiedAt }
        let flooded = listing.count >= Self.requestPages * PublicStoreLimits.pageSize || candidates.count > Self.requestCandidates
        let boxes = try await store.fetch(recordNames: candidates.prefix(Self.requestCandidates).map(\.recordName), withPhoto: false)
        let removed = Set(pub.roster.filter { $0.state == .removed }.map(\.userID))
        var byUser: [UserID: (PublicJoinRequest, Date)] = [:]
        var unreadable = 0, other = 0
        for b in boxes where b.creator != pub.myUserID && b.box.count <= Self.maxRequestBox {
            guard let outer: PublicEnvelope = SharedCodec.decode(b.box), outer.k == PublicEnvelope.request,
                  let env = try? SignedEnvelope.decode(outer.body), env.isValid(tag: reqTag, expectedSigner: env.signer),
                  let plain = try? SealedToKey.open(env.sealed, with: ident.agreement, purpose: "join|\(reqTag)|\(b.recordName)"),
                  let r: JoinRequestPayload = SharedCodec.decode(plain), r.streakID == id.uuidString,
                  r.signingKey == env.signer, r.agreementKey.count == 32 else { unreadable += 1; continue }
            if pub.declined.contains(r.signingKey) { other += 1; continue }
            if pub.roster.contains(where: { $0.signingKey == r.signingKey }) { other += 1; continue }        // already answered Yes
            guard Limits.plausibleDay(r.joinDay, joinDay: streak(id)?.createdDay ?? today, today: today) else { unreadable += 1; continue }
            if let old = byUser[b.creator], old.1 >= b.modifiedAt { continue }
            byUser[b.creator] = (PublicJoinRequest(userID: b.creator, name: NameRule.display(r.name), signingKey: r.signingKey,
                                                   agreementKey: r.agreementKey, joinDay: r.joinDay, timeZoneID: r.timeZoneID,
                                                   recordName: b.recordName, askedAt: b.modifiedAt,
                                                   wasRemoved: removed.contains(b.creator) ? true : nil), b.modifiedAt)
        }
        // People who were removed before come last and are marked; the owner decides.
        let requests = Array(byUser.values.map(\.0)
            .sorted { ($0.wasRemoved == true ? 1 : 0, $0.userID) < ($1.wasRemoved == true ? 1 : 0, $1.userID) }
            .prefix(Self.requestCandidates))
        let check = RequestCheck(at: now(), listed: listing.count, shown: requests.count, skippedUnreadable: unreadable, skippedOther: other)
        if joinPushRetryAt[id] != nil, requests.contains(where: { r in !pub.requests.contains { $0.userID == r.userID } }) {
            joinRequestArrived?(id)                                           // no visible push for it: a local note instead
        }
        edit(id) { $0.pub?.requests = requests; $0.pub?.requestsFlooded = flooded; $0.pub?.requestCheck = check }
    }

    /// Joiner: say in plain words what the last look for the owner's answer found.
    func noteCheck(_ id: UUID, _ text: String, listed: Int) {
        let at = now()
        edit(id) { $0.pub?.requestCheck = RequestCheck(at: at, listed: listed, error: text) }
    }

    /// Owner: say in plain words why the last check failed (it used to vanish: the screens never showed the error).
    func noteRequestCheckFailed(_ id: UUID, _ error: Error) {
        guard streak(id)?.pub != nil else { return }
        let text = (error as? StepFailure).map { "\($0.step): \($0.error)" } ?? "\(error)"
        let at = now()
        edit(id) { st in
            var c = st.pub?.requestCheck ?? RequestCheck(at: at)
            c.at = at; c.error = text
            st.pub?.requestCheck = c
        }
    }

    /// My one member record: link, heartbeat, my last 60 days of results and my breaks. Sent only when it changed.
    func publishMine(_ id: UUID, leftDay: LocalDay? = nil) async throws {
        guard let s = streak(id), let pub = s.pub, pub.joinState == .joined || leftDay != nil,
              let me = s.members.last(where: { $0.memberID == AppData.meID && $0.leftDay == nil }) else { return }
        let ident = try identity(id), k = try streakKey(id, generation: pub.generation)
        let d = local.snapshot
        let saved = Set(d.savedDays[me.habitID.uuidString] ?? [])
        let from = max(me.joinDay, today.adding(-Self.resultsPublished))
        let results = d.results.filter { $0.memberID == AppData.meID && $0.habitID == me.habitID && $0.day >= from }
            .sorted { $0.day < $1.day }
            .map { ResultPayload(habitID: $0.habitID, day: $0.day, status: $0.status, updatedAt: $0.updatedAt,
                                 timeZoneID: $0.timeZoneID, settled: $0.settled, saved: saved.contains($0.day)) }
        let breaks = d.exceptions.filter { $0.ownerID == nil && $0.habitID == me.habitID && $0.state == .approved && $0.endDay >= me.joinDay }
            .map { ExceptionPayload(id: $0.id, habitID: $0.habitID, startDay: $0.startDay, endDay: $0.endDay,
                                    reason: $0.reason.rawValue, state: $0.state.rawValue, note: $0.shareNote ? $0.note : nil) }
        let heartbeat = (0..<Limits.heartbeatDays).map { today.adding(-$0) }.filter { $0 >= me.joinDay.adding(-3) }.sorted()
        // D2: my own target from my habit, dated today when it changed. Kept on my row so this phone judges me the same.
        let myTarget = d.habits.first { $0.id == me.habitID }.map { MemberTargets.target(of: $0.schedule) } ?? s.goal.target(at: today)
        let myTargets = MemberTargets.updated(me.targets, current: myTarget, joinDay: me.joinDay, today: today)
        if myTargets != me.targets {
            let mine = me.memberID
            edit(id) { st in if let i = st.members.lastIndex(where: { $0.memberID == mine && $0.leftDay == nil }) { st.members[i].targets = myTargets } }
        }
        let payload = MemberPayload(streakID: id.uuidString, signingKey: ident.signingPublic,
                                    link: StreakLinkPayload(streakID: id.uuidString, habitID: me.habitID, name: displayName(),
                                                            joinDay: me.joinDay, timeZoneID: timeZone.identifier),
                                    heartbeat: heartbeat, results: results, exceptions: breaks, leftDay: leftDay,
                                    photos: Array(pub.myPhotos.filter { $0.day >= today.adding(-Self.photoListDays) }
                                        .sorted { $0.day > $1.day }.prefix(Self.photoListMax)).map(\.published),
                                    feed: feedMarks?(me.habitID), target: myTargets,
                                    avatar: Avatars.mine(seed: pub.myUserID))
        let plain = try SharedCodec.encodeStrict(payload)
        let digest = SHA256.hash(data: plain + Data(k.tag.utf8)).map { String(format: "%02x", $0) }.joined()
        let pair = "\(id.uuidString)|\(pub.myUserID)|member"
        let want = k.memberName(pub.myUserID)
        // A record under a random name (or under the name of an older key) moves to the derived name once, then the old one goes.
        var migrating = pub.myRecordName != want && !byName.derivedDenied.contains(pair)
        guard digest != pub.publishedDigest || migrating else { return }
        func put(_ name: String) async throws {
            let ctx = BoxContext(tag: k.tag, recordName: name, kind: PublicEnvelope.member, generation: k.generation)
            let sealed = try Box.seal(plain, key: k.encKey, context: ctx)
            try await store.save(recordName: name, tag: k.tag,
                                 box: try SharedCodec.encodeStrict(PublicEnvelope(k: PublicEnvelope.member, body: sealed)))
            unqueueDelete(name)
        }
        if migrating {
            do { try await put(want) } catch BackendError.permissionDenied {
                byName.derivedDenied.insert(pair)                      // a stranger holds the derived name: keep the old one
                migrating = false
                try await put(pub.myRecordName)
            }
        } else {
            try await put(pub.myRecordName)
        }
        let old = pub.myRecordName
        edit(id) { $0.pub?.publishedDigest = digest; if migrating { $0.pub?.myRecordName = want } }
        if migrating { queueDeletes([old]) }
    }

    /// Owner: send the hub again when the judged periods changed (owner authority over everyone's cache).
    private func publishHubIfChanged(_ id: UUID) async throws {
        guard let s = streak(id), var pub = s.pub, pub.isOwner else { return }
        let k = try streakKey(id, generation: pub.generation)
        let boxes = try await store.query(tag: k.tag, creator: pub.myUserID)
        if let found = newestSigned(boxes, kind: PublicEnvelope.hub, tag: k.tag, signer: pub.ownerSigningKey, minEpoch: 0),
           let plain = try? Box.open(found.0.sealed, key: k.encKey,
                                     context: BoxContext(tag: k.tag, recordName: found.1.recordName, kind: PublicEnvelope.hub,
                                                         generation: found.0.generation, epoch: found.0.epoch)),
           let hub: HubPayload = SharedCodec.decode(plain), hub.periods == SharedRecordRules.payload(runs: s.ledger, streakID: id),
           hub.goal == SharedRecordRules.payload(s, owner: pub.ownerUserID) {
            return
        }
        if boxes.isEmpty { return }        // not visible yet (lag): never rewrite on a guess
        try await writeHub(s, pub: &pub)
        let final = pub
        edit(id) { $0.pub = final }
    }

    // MARK: Importing the others

    /// Each roster member's own record (by creator, signed key must match the roster), validated and capped like the
    /// private-DB path. A person whose record was not read this time keeps what this phone already had.
    /// shortcut: mirrors SharedStreakSharing.importOthers; merge the two when the CKShare path is removed (P7).
    @discardableResult
    func importOthers(_ id: UUID) async throws -> [UserID: LocalDay] {
        guard let s = streak(id), let pub = s.pub else { return [:] }
        var leavers: [UserID: LocalDay] = [:]
        let k = try streakKey(id, generation: pub.generation)
        let maxUpdated = now().addingTimeInterval(86_400)
        var members: [SharedStreakMember] = []
        var results: [DayResult] = []
        var exceptions: [StreakException] = []
        var readIDs = Set<UUID>()
        var listedPhotos: [UserID: [PhotoRef]] = [:]
        var feeds: [UserID: FeedMarks?] = [:]
        let approvedOthers = pub.roster.filter { $0.state == .approved && $0.userID != pub.myUserID }.map(\.userID)
        let pre = await prefetchByName(id, key: k, users: Array(Set(approvedOthers)), for: .member)
        for e in pub.roster where e.userID != pub.myUserID {
            let mid = SharedStreakSharing.memberID(e.userID, joinDay: e.joinDay, stint: e.stint)
            let known = s.members.first { $0.memberID == mid }
            var habitID = known?.habitID ?? SharedStreakSharing.noHabit
            var heartbeats: Set<LocalDay> = known?.heartbeatDays.union([e.joinDay]) ?? [e.joinDay]
            var tz = known?.timeZoneID ?? e.timeZoneID
            var targets = known?.targets
            var avatar = known?.avatar
            if e.state == .approved {
                let boxes = await self.boxes(id, key: k, user: e.userID, kind: .member, pre: pre) ?? []
                let newest = boxes.filter { $0.creator == e.userID }.sorted { $0.modifiedAt > $1.modifiedAt }
                for b in newest {
                    guard let outer: PublicEnvelope = SharedCodec.decode(b.box), outer.k == PublicEnvelope.member,
                          let plain = try? Box.open(outer.body, key: k.encKey,
                                                    context: BoxContext(tag: k.tag, recordName: b.recordName, kind: PublicEnvelope.member,
                                                                        generation: k.generation)),
                          let p: MemberPayload = SharedCodec.decode(plain), p.streakID == id.uuidString,
                          p.signingKey == e.signingKey else { continue }            // another member's forgery under this creator? never
                    readIDs.insert(mid)
                    listedPhotos[e.userID] = p.photos ?? []
                    feeds[e.userID] = p.feed
                    targets = MemberTargets.cleaned(p.target, schedule: s.goal.schedule, today: today)
                    avatar = Avatars.valid(p.avatar)
                    if let left = p.leftDay, left >= e.joinDay, left <= today.adding(1) { leavers[e.userID] = left }   // their tombstone
                    if p.link.streakID == id.uuidString, p.link.joinDay >= s.createdDay.adding(-1), p.link.joinDay <= today.adding(1) {
                        habitID = p.link.habitID
                        tz = TimeZone(identifier: p.link.timeZoneID) != nil ? p.link.timeZoneID : "UTC"
                    }
                    heartbeats.formUnion(p.heartbeat.filter { $0 <= today }.suffix(Limits.heartbeatDays))
                    var mine: [DayResult] = []
                    for r in p.results where r.habitID == habitID && Limits.plausibleDay(r.day, joinDay: e.joinDay, today: today) && r.day >= e.joinDay {
                        let zoneID = TimeZone(identifier: r.timeZoneID) != nil ? r.timeZoneID : tz
                        mine.append(DayResult(memberID: mid, habitID: habitID, day: r.day, status: r.status,
                                              updatedAt: min(r.updatedAt, maxUpdated), timeZoneID: zoneID,
                                              settled: r.settled && Limits.dayHasEnded(r.day, tzID: zoneID, now: now()),
                                              saved: r.saved == true))
                    }
                    let exc = p.exceptions.compactMap { $0.habitID == habitID ? $0.validated(owner: mid, joinDay: e.joinDay, today: today, now: now()) : nil }
                    results += mine.sorted { $0.day > $1.day }.prefix(Self.resultsPerMember)
                    exceptions += exc.sorted { $0.startDay > $1.startDay }.prefix(Self.exceptionsPerMember)
                    break                                                          // the newest valid record only
                }
            }
            let left: LocalDay? = (e.state == .left || e.state == .removed) ? (e.leftDay ?? today) : nil
            let name = Limits.clean(e.name, max: 40)
            members.append(SharedStreakMember(memberID: mid, userID: e.userID, name: name.isEmpty ? tr("Friend") : name, habitID: habitID,
                                              joinDay: e.joinDay, isCreator: e.userID == s.creatorUserID && e.stint == 0,
                                              leftDay: left, timeZoneID: tz, heartbeatDays: heartbeats, targets: targets))
            members[members.count - 1].avatar = avatar
        }
        // Members not read this time keep what this phone had; people no longer approved drop out.
        let approved = Set(pub.roster.filter { $0.state == .approved }.map(\.userID))
        local.update { d in
            guard let i = d.sharedStreaks.firstIndex(where: { $0.id == id }) else { return }
            // A friend's streak number and flame come from the same record as their check-in, so they are written in the SAME
            // update as the check-in (they used to follow after the photo fetch: the Feed showed the post, the old number stayed).
            for (u, f) in feeds { d.sharedStreaks[i].feedMarks[u] = f ?? nil }
            d.sharedStreaks[i].feedMarks = d.sharedStreaks[i].feedMarks.filter { approved.contains($0.key) }
            let mine = d.sharedStreaks[i].members.filter { $0.memberID == AppData.meID }
            d.sharedStreaks[i].members = (mine + members).sorted { $0.joinDay < $1.joinDay || ($0.joinDay == $1.joinDay && $0.isCreator) }
            d.exceptions.removeAll { e in e.ownerID.map(readIDs.contains) ?? false }
            d.exceptions += exceptions
            var index: [ResultIndex.Key: Int] = [:]
            for (n, r) in d.results.enumerated() where readIDs.contains(r.memberID) { index[.init(memberID: r.memberID, habitID: r.habitID, day: r.day)] = n }
            for incoming in results {
                let key = ResultIndex.Key(memberID: incoming.memberID, habitID: incoming.habitID, day: incoming.day)
                if let n = index[key] { d.results[n] = ResultMerge.accept(incoming: incoming, existing: d.results[n], dayIsFinal: d.results[n].settled) }
                else { d.results.append(incoming) }
            }
        }
        await refreshPhotos(id, listed: listedPhotos)
        return leavers
    }
}
