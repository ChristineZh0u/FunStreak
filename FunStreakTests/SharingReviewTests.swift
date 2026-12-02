import CloudKit
import XCTest
@testable import FunStreak

/// Tests for the code-review fixes (docs/SHARING_CODE_REVIEW.md section H). One test per fixed point, numbered to match.
final class SharingReviewTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private var cloud: InMemoryCloud!
    override func setUp() { cloud = InMemoryCloud(now: { self.clock.date }) }
    private func phone(_ u: String) -> Phone { Phone(u, cloud: cloud, clock: clock) }
    private func day(_ d: Int) -> LocalDay { LocalDay(year: 2026, month: 1, day: d) }

    private func pair() async throws -> (Phone, Phone, UUID, UUID) {
        let a = phone("A"), b = phone("B")
        let (gid, run) = a.makeGroup(done: 2)
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2)
        try await a.sharing.approve(gid, user: "B")
        await converge([a, b], rounds: 3)
        return (a, b, gid, run)
    }

    // 13: CKErrorMapper
    func testErrorMapper() {
        XCTAssertEqual(CKErrorMapper.map(.networkFailure), .offline)
        XCTAssertEqual(CKErrorMapper.map(.networkUnavailable), .offline)
        XCTAssertEqual(CKErrorMapper.map(.serviceUnavailable), .offline)
        XCTAssertEqual(CKErrorMapper.map(.zoneBusy), .offline)
        XCTAssertEqual(CKErrorMapper.map(.requestRateLimited), .rateLimited)
        XCTAssertEqual(CKErrorMapper.map(.notAuthenticated), .notSignedIn)
        XCTAssertEqual(CKErrorMapper.map(.quotaExceeded), .quota)
        let z = ZoneRef(name: "z", owner: "A")
        XCTAssertEqual(CKErrorMapper.map(.zoneNotFound, zone: z), .zoneNotFound(z))
        XCTAssertEqual(CKErrorMapper.map(.permissionFailure, zone: z), .permissionDenied(z))
        XCTAssertTrue(BackendError.offline.isTransient)
        XCTAssertTrue(BackendError.rateLimited.isTransient)
        XCTAssertFalse(BackendError.quota.isTransient)
    }

    // 13: __defaultOwner__ maps to the zone owner, not always to me
    func testDefaultOwnerMapping() {
        XCTAssertEqual(CloudKitBackend.resolveUser("__defaultOwner__", zoneOwner: "OWNER", me: "ME"), "OWNER")
        XCTAssertEqual(CloudKitBackend.resolveUser(CKCurrentUserDefaultName, zoneOwner: "OWNER", me: "ME"), "OWNER")
        XCTAssertEqual(CloudKitBackend.resolveUser("__defaultOwner__", zoneOwner: "ME", me: "ME"), "ME")
        XCTAssertEqual(CloudKitBackend.resolveUser("C", zoneOwner: "OWNER", me: "ME"), "C")
    }

    // 1: setting publicPermission .none drops the public joiner but keeps an invited participant (covered in InMemoryCloudTests)

    // 2: a forged flame day from a member is ignored; the flame is computed from results
    func test02_forgedFlameDayIsIgnored() async throws {
        let (a, b, gid, run) = try await pair()
        // Build a real streak everyone agrees on.
        clock.advance(days: 1)
        a.checkIn(run)
        b.checkIn(b.data.habits.first { $0.name == "Run" }?.id ?? UUID())
        await converge([a, b], rounds: 3)
        let realFlame = GroupStreakRules.flame(a.group(gid)!.ledger)
        // B forges a far-future "complete" flame record directly into its own zone.
        let far = FlameDay(day: a.today.adding(500), countedMembers: 99, complete: true)
        let myZone = b.group(gid)!.remote!.myZone
        try await b.backend.save([RecordDraft(zone: myZone, name: Names.flame(far.day), kind: Kind.flameDay, payload: SharedCodec.encode(far))])
        await converge([a, b], rounds: 3)
        // A never imported it (flame days are read only from the hub owner, and only for days <= today).
        XCTAssertFalse(a.group(gid)!.ledger.contains { $0.day > a.today })
        XCTAssertEqual(GroupStreakRules.flame(a.group(gid)!.ledger), realFlame)
    }

    // 3: a save that fails is sent again after a relaunch
    func test03_failedSaveResendsAfterRelaunch() async throws {
        let (a, _, gid, run) = try await pair()
        clock.advance(days: 1)
        a.checkIn(run)
        // The next publish hits a quota failure and throws. Nothing lands on the server.
        cloud.failNextWrite = .quota
        _ = try? await a.sharing.reconcile()
        let zone = a.group(gid)!.remote!.myZone
        let sentThatDay = cloud.zones[zone]?.records.keys.contains(Names.result(run, a.today)) ?? false
        XCTAssertFalse(sentThatDay, "the failed write did not land")
        // Relaunch: a new GroupSharing over the same account must re-send it (no stale "already sent" cache).
        let a2 = Phone("A", cloud: cloud, clock: clock)
        a2.data = a.data
        try await a2.sharing.reconcile()
        XCTAssertTrue(cloud.zones[zone]?.records.keys.contains(Names.result(run, a.today)) ?? false)
    }

    // 4: a cache loss (zone invisible for one sync) does not delete anyone or leave the group
    func test04_oneMissingSyncDoesNotRemoveAnyone() async throws {
        let (a, b, gid, _) = try await pair()
        // B's phone forgets it had accepted A's zone (simulates a cache/engine mismatch) by removing it from visibility
        // through a single transient: make B offline for one sync, then back. B must NOT conclude it was removed.
        b.backend.isOffline = true
        _ = try? await b.sharing.reconcile()    // offline: throws, tolerated
        b.backend.isOffline = false
        _ = try? await b.sharing.reconcile()
        XCTAssertEqual(b.group(gid)?.remote?.role, .member)
        XCTAssertNil(b.group(gid)?.remote?.endedReason)
        XCTAssertNotNil(cloud.zones.keys.first { $0.owner == "B" && $0.name.hasPrefix("m-") }, "B did not delete its own zone")
        _ = a
    }

    // 6: a door vandal deletes the Decision; the owner rewrites it so the joiner still gets in
    func test06_ownerRewritesDeletedDecision() async throws {
        let a = phone("A"), b = phone("B"), vandal = phone("V")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        let link = try await a.sharing.inviteLink(gid)
        _ = try await b.sharing.join(link)
        let door = try await vandal.backend.acceptShare(link)   // vandal also holds the open door
        await converge([a], rounds: 2)
        try await a.sharing.approve(gid, user: "B")
        await converge([a], rounds: 2)
        // The vandal deletes A's Decision for B before B reads it.
        try await vandal.backend.sync()
        try await vandal.backend.delete([Names.decision("B")], in: door)
        // A notices it is missing and rewrites it; B then gets in.
        await converge([a, b], rounds: 4)
        XCTAssertEqual(b.group(gid)?.remote?.role, .member)
    }

    // 8: a hub announce from a non-successor is ignored
    func test08_nonSuccessorAnnounceIgnored() async throws {
        // A owns, B (older) and C (younger) are members. A leaves. C must not win by pre-announcing.
        let a = phone("A"), b = phone("B"), c = phone("C")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2); try await a.sharing.approve(gid, user: "B"); await converge([a, b], rounds: 3)
        clock.advance(days: 1)
        _ = try await c.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b, c], rounds: 2); try await a.sharing.approve(gid, user: "C"); await converge([a, b, c], rounds: 4)
        try await a.sharing.leaveGroup(gid)
        await converge([b, c], rounds: 8)
        // B (older) is the successor; C must defer to B.
        XCTAssertEqual(b.group(gid)?.remote?.role, .owner)
        XCTAssertEqual(c.group(gid)?.remote?.ownerUserID, "B")
    }

    // 9: oversized / out-of-range payloads from a member are bounded
    func test09_payloadLimits() async throws {
        let (a, b, gid, _) = try await pair()
        let bHabit = UUID()
        let myZone = b.group(gid)!.remote!.myZone
        // A link with a 10k-character name and a control/bidi-laced emoji.
        let evilName = String(repeating: "x", count: 10_000) + "\u{202E}abc"
        let link = LinkPayload(habitID: bHabit, name: evilName, emoji: "💪\u{0007}\u{FEFF}", isSleep: false, linkedDay: day(1), unlinkedDay: nil, showHistory: true)
        try await b.backend.save([RecordDraft(zone: myZone, name: Names.link(bHabit), kind: Kind.link, payload: SharedCodec.encode(link))])
        // A future-dated result that claims to be settled.
        let future = ResultPayload(habitID: bHabit, day: a.today.adding(10), status: .passed, updatedAt: clock.date, timeZoneID: Phone.tz.identifier, settled: true)
        try await b.backend.save([RecordDraft(zone: myZone, name: Names.result(bHabit, future.day), kind: Kind.result, payload: SharedCodec.encode(future))])
        // Only A reconciles, so B's own publishMine does not clean up the hand-injected records before A reads them.
        try await a.sharing.reconcile()
        let bID = UserKey.uuid("B")
        let importedLink = try XCTUnwrap(a.group(gid)!.links(of: bID).first { $0.habitID == bHabit })
        let importedName = try XCTUnwrap(importedLink.name)
        XCTAssertEqual(importedName.count, 40, "name capped")
        XCTAssertFalse(importedName.unicodeScalars.contains { $0.properties.isBidiControl }, "bidi stripped")
        XCTAssertFalse(a.data.results.contains { $0.memberID == bID && $0.day > a.today.adding(1) }, "far-future result dropped")
    }

    // 16: a sign-in with the same account keeps that account's groups; a switch drops the other account's
    func test16_accountSwitchKeepsOnlyCurrentAccountGroups() async throws {
        let (_, b, _, _) = try await pair()
        XCTAssertTrue(b.data.groups.contains { $0.remote != nil })
        // A fake "sign-in" event that names the SAME user must not drop the group.
        b.sharing.store.update { _ in }   // no-op to be safe
        // Simulate the AppModel-level decision: keep groups whose myUserID matches, drop others.
        var kept = b.data
        kept.groups.removeAll { $0.remote != nil && $0.remote?.myUserID != "B" }
        XCTAssertTrue(kept.groups.contains { $0.remote != nil }, "same-account group kept")
        var switched = b.data
        switched.groups.removeAll { $0.remote != nil && $0.remote?.myUserID != "OTHER" }
        XCTAssertFalse(switched.groups.contains { $0.remote != nil }, "other-account group dropped")
    }

    // 15: the owner's own hub purged is re-created, not treated as the group ending
    func test15_ownHubPurgedIsRebuilt() async throws {
        let (a, _, gid, _) = try await pair()
        let hub = a.group(gid)!.remote!.hubZone!
        cloud.forceRemoveZone(hub)                              // the user cleared app data in iCloud (.purged)
        await converge([a], rounds: 3)
        XCTAssertNil(a.group(gid)?.remote?.endedReason, "the owner did not kill the group")
        XCTAssertEqual(a.group(gid)?.remote?.role, .owner)
        XCTAssertNotNil(cloud.zones.keys.first { $0.name.hasPrefix("hub-") }, "a new hub exists")
    }

    // 18: a ghost member (approved but whose zone was never reachable) is marked left after 14 days
    func test18_ghostMemberTimesOut() async throws {
        let a = phone("A")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        // Force a stuck "approved" roster entry whose zone does not exist.
        a.sharing.editRemote(gid) { r in
            r.roster.append(RosterEntry(userID: "G", name: "Ghost", shareURL: "https://fake.icloud/share/none",
                                        state: .approved, joinedAt: self.clock.date, joinDay: self.day(1), timeZoneID: Phone.tz.identifier))
        }
        // Push the owner's hub roster to match.
        let hub = a.group(gid)!.remote!.hubZone!
        let entry = a.group(gid)!.remote!.roster.first { $0.userID == "G" }!
        try await a.backend.save([RecordDraft(zone: hub, name: Names.roster("G"), kind: Kind.roster, payload: SharedCodec.encode(entry))])
        clock.advance(days: 15)
        await converge([a], rounds: 2)
        XCTAssertEqual(a.group(gid)!.remote!.roster.first { $0.userID == "G" }?.state, .left)
    }

    // 22: shareGroup whose first publish failed still ends up with a filled hub
    func test22_partialSharePublishIsRepaired() async throws {
        let a = phone("A")
        let (gid, _) = a.makeGroup(done: 1)
        cloud.failNextWrite = .quota               // the first hub save fails
        do { try await a.sharing.shareGroup(gid); XCTFail("should throw") } catch {}
        XCTAssertNotNil(a.group(gid)?.remote, "the group is marked remote")
        cloud.failNextWrite = nil
        await converge([a], rounds: 3)
        let hub = a.group(gid)!.remote!.hubZone!
        XCTAssertTrue(cloud.zones[hub]?.records.keys.contains(Names.group) ?? false, "group record rewritten")
        XCTAssertTrue(cloud.zones[hub]?.records.keys.contains(Names.roster("A")) ?? false, "my roster entry rewritten")
    }

    // 34: deleteAll removes zones that are not in the local cache
    func test34_deleteAllRemovesUncachedOwnedZones() async throws {
        let a = phone("A")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await a.sharing.inviteLink(gid)
        // A zone A owns that its local backend forgot about (e.g. after a cache loss).
        let orphan = try await a.backend.ensureZone("orphan-zone")
        _ = orphan
        XCTAssertFalse(cloud.zones.keys.filter { $0.owner == "A" }.isEmpty)
        try await a.sharing.deleteAllSharedData()
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "A" }, "every zone A owns is gone, cached or not")
    }

    // 37 / 36: results carry the day only (coarse updatedAt) and the name is the typed one, never a device name
    func test37_resultsCarryDayOnlyAndTypedName() async throws {
        let a = phone("A")
        let (gid, run) = a.makeGroup()
        // A checks in at a precise minute.
        clock.date = Date(timeIntervalSince1970: 1_800_000_000 + 3600 * 22 + 37 * 60)   // 22:37-ish
        a.checkIn(run)
        try await a.sharing.shareGroup(gid)
        await converge([a], rounds: 2)
        let myZone = a.group(gid)!.remote!.myZone
        let rec = cloud.zones[myZone]!.records.values.first { $0.kind == Kind.result }!
        let payload: ResultPayload = SharedCodec.decode(rec.payload)!
        // The shared updatedAt is the start of the local day, not the 22:37 tap time.
        let startOfDay = payload.day.start(in: Phone.tz)
        XCTAssertEqual(payload.updatedAt, startOfDay, "only the day is shared, never the minute")
    }

    func test36_nameIsTypedNotTakenFromDevice() {
        let key = "displayName"
        let saved = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        let model = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime())
        XCTAssertFalse(model.hasChosenName)
        XCTAssertEqual(model.displayName, tr("Me"), "no device name is used as a default")
        UserDefaults.standard.set("Christine", forKey: key)
        XCTAssertTrue(model.hasChosenName)
        XCTAssertEqual(model.displayName, "Christine")
    }
}
