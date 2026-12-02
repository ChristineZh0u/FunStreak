import XCTest
@testable import FunStreak

/// M5: leave, remove, hand-off, end, delete all, and the anonymous flame ledger.
final class LeavingTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private var cloud: InMemoryCloud!

    override func setUp() { cloud = InMemoryCloud(now: { self.clock.date }) }

    private func phone(_ user: String) -> Phone { Phone(user, cloud: cloud, clock: clock) }

    /// A shares a group, B joins a day later, C a day after that. Everyone is let in and sees everyone.
    private func threeMembers() async throws -> (a: Phone, b: Phone, c: Phone, gid: UUID) {
        let a = phone("A"), b = phone("B"), c = phone("C")
        let (gid, _) = a.makeGroup(done: 2)
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2)
        try await a.sharing.approve(gid, user: "B")
        await converge([a, b])
        clock.advance(days: 1)
        _ = try await c.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b, c], rounds: 2)
        try await a.sharing.approve(gid, user: "C")
        await converge([a, b, c], rounds: 8)
        XCTAssertEqual(c.group(gid)?.remote?.role, .member)
        return (a, b, c, gid)
    }

    private func setLedger(_ phone: Phone, _ gid: UUID, _ days: [FlameDay]) {
        phone.update { d in d.groups[d.groups.firstIndex { $0.id == gid }!].ledger = days }
    }

    // MARK: Succession (pure)

    func testSuccessionPicksTheOldestRemainingApprovedMember() {
        func entry(_ u: String, _ t: TimeInterval, _ s: RosterState = .approved) -> RosterEntry {
            RosterEntry(userID: u, name: u, shareURL: "", state: s, joinedAt: Date(timeIntervalSince1970: t),
                        joinDay: LocalDay(year: 2026, month: 1, day: 1), timeZoneID: "UTC")
        }
        let roster = [entry("A", 1), entry("B", 2), entry("C", 3), entry("D", 2), entry("E", 0, .pending), entry("F", 0, .left)]
        XCTAssertEqual(OwnerSuccession.next(roster: roster, excluding: ["A"]), "B")             // B and D tie, B < D
        XCTAssertEqual(OwnerSuccession.next(roster: roster, excluding: ["A", "B"]), "D")
        XCTAssertEqual(OwnerSuccession.next(roster: roster, excluding: ["A", "B", "C", "D"]), nil)
    }

    // MARK: Leaving

    func testALeaverTakesTheirDataButTheAnonymousLedgerStays() async throws {
        let (a, b, c, gid) = try await threeMembers()
        let day = a.today
        let ledger = (1...3).map { FlameDay(day: day.adding(-$0), countedMembers: 2, complete: true) }
        setLedger(a, gid, ledger)
        await converge([a, b, c], rounds: 3)
        XCTAssertEqual(GroupStreakRules.flame(b.group(gid)!.ledger), 3)
        let cID = UserKey.uuid("C")

        try await c.sharing.leaveGroup(gid)
        XCTAssertNil(c.group(gid), "gone from C's phone")
        await converge([a, b], rounds: 4)

        let aRoster = a.group(gid)!.remote!.roster.first { $0.userID == "C" }
        XCTAssertEqual(aRoster?.state, .left)
        XCTAssertNotNil(aRoster?.leftDay)
        XCTAssertNotNil(b.member(gid, "C")?.leftDay, "B learns it from the hub")
        for p in [a, b] {
            XCTAssertTrue(p.data.results.filter { $0.memberID == cID }.isEmpty, "\(p.user): C's results are deleted")
            XCTAssertTrue(p.group(gid)!.links(of: cID).isEmpty)
            XCTAssertEqual(GroupStreakRules.flame(p.group(gid)!.ledger), 3, "\(p.user): the flame does not change")
        }
        // The ledger holds no names and no habits.
        let json = String(decoding: SharedCodec.encode(ledger[0]), as: UTF8.self)
        XCTAssertFalse(json.contains("C") || json.contains("Run"))
        XCTAssertEqual(Set((try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]).keys), ["day", "countedMembers", "complete"])
        // C's zone is gone from the cloud.
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "C" && $0.name.hasPrefix("m-") })
    }

    func testLeavingOneGroupLeavesMyOtherGroupsAndHabitsAlone() async throws {
        let a = phone("A"), b = phone("B")
        let (g1, _) = a.makeGroup(name: "One", habit: "Run")
        let (g2, _) = a.makeGroup(name: "Two", habit: "Read", emoji: "📚")
        try await a.sharing.shareGroup(g1)
        try await a.sharing.shareGroup(g2)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(g2))
        await converge([a, b], rounds: 2)
        try await a.sharing.approve(g2, user: "B")
        await converge([a, b])
        a.update { $0.results.append(DayResult(memberID: AppData.meID, habitID: $0.habits[0].id, day: a.today, status: .done,
                                               updatedAt: clock.date, timeZoneID: Phone.tz.identifier)) }
        // B leaves group two. A's group one, A's habits and A's results are untouched.
        try await b.sharing.leaveGroup(g2)
        await converge([a, b])
        XCTAssertNotNil(a.group(g1)?.remote)
        XCTAssertEqual(a.data.habits.count, 2)
        XCTAssertEqual(a.data.results.count, 1)
        let zones = await a.backend.visibleZones()
        XCTAssertTrue(zones.contains { $0.name.hasPrefix("m-\(g1.uuidString.lowercased())") })
    }

    func testAPendingJoinerCanCancel() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        try await b.sharing.leaveGroup(gid)
        XCTAssertNil(b.group(gid))
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "B" })
    }

    // MARK: Removing

    func testOwnerRemovesAMemberAndSeesRemovalPendingUntilEveryPhoneActed() async throws {
        let (a, b, c, gid) = try await threeMembers()
        try await a.sharing.removeMember(gid, user: "C")
        let pendingAtOnce = await a.sharing.removalPending(gid, user: "C")
        XCTAssertTrue(pendingAtOnce, "B has not acted yet")
        await converge([b], rounds: 1)
        await converge([a], rounds: 1)
        let pendingAfter = await a.sharing.removalPending(gid, user: "C")
        XCTAssertFalse(pendingAfter)
        await converge([c, a, b], rounds: 4)

        XCTAssertEqual(c.group(gid)?.remote?.endedReason, .removed)
        let seen = await c.backend.visibleZones()
        XCTAssertFalse(seen.contains { $0.owner != "C" })
        XCTAssertEqual(a.group(gid)!.remote!.roster.first { $0.userID == "C" }?.state, .removed)
        for z in [a.group(gid)!.remote!.myZone, b.group(gid)!.remote!.myZone] {
            let who = try await (z.owner == "A" ? a : b).backend.participants(of: z).map(\.userID)
            XCTAssertFalse(who.contains("C"), "C is not a participant of \(z)")
        }
    }

    func testOnlyTheOwnerRemovesPeople() async throws {
        let (_, b, _, gid) = try await threeMembers()
        do { try await b.sharing.removeMember(gid, user: "C"); XCTFail() } catch let e as SharingError { XCTAssertEqual(e, .notOwner) }
    }

    // MARK: Hand-off (D3)

    func testWhenTheOwnerLeavesTheOldestMemberTakesOverAndTheFlameSurvives() async throws {
        let (a, b, c, gid) = try await threeMembers()
        let day = a.today
        setLedger(a, gid, (1...4).map { FlameDay(day: day.adding(-$0), countedMembers: 3, complete: true) })
        await converge([a, b, c], rounds: 3)

        try await a.sharing.leaveGroup(gid)
        XCTAssertNil(a.group(gid))
        await converge([b, c], rounds: 6)

        XCTAssertEqual(b.group(gid)?.remote?.role, .owner, "B joined first")
        XCTAssertEqual(b.group(gid)?.remote?.hubZone?.owner, "B")
        XCTAssertEqual(c.group(gid)?.remote?.role, .member)
        XCTAssertEqual(c.group(gid)?.remote?.ownerUserID, "B")
        XCTAssertEqual(c.group(gid)?.remote?.hubZone?.owner, "B")
        XCTAssertEqual(b.group(gid)!.remote!.roster.first { $0.userID == "A" }?.state, .left)
        XCTAssertEqual(c.group(gid)!.remote!.roster.first { $0.userID == "A" }?.state, .left)
        for p in [b, c] { XCTAssertEqual(GroupStreakRules.flame(p.group(gid)!.ledger), 4, "\(p.user) keeps the flame") }
        // They still see each other.
        XCTAssertEqual(Set(c.group(gid)!.remote!.acceptedZones.map(\.owner)), ["B"])

        // The new owner can invite, and a member can let the newcomer in.
        let d = phone("D")
        _ = try await d.sharing.join(try await b.sharing.inviteLink(gid))
        await converge([b, c, d], rounds: 2)
        try await c.sharing.approve(gid, user: "D")
        await converge([b, c, d], rounds: 8)
        XCTAssertEqual(d.group(gid)?.remote?.role, .member)
    }

    func testOnlyTheSuccessorRebuildsTheHub() async throws {
        let (a, b, c, gid) = try await threeMembers()
        try await a.sharing.leaveGroup(gid)
        await converge([c], rounds: 3)                       // C is not the oldest: it waits
        XCTAssertEqual(c.group(gid)?.remote?.role, .member)
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "C" && $0.name.hasPrefix("hub-") })
        await converge([b, c], rounds: 4)
        XCTAssertEqual(b.group(gid)?.remote?.role, .owner)
    }

    func testTheLastMemberOwnerLeavingEndsEverythingInTheCloud() async throws {
        let a = phone("A")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await a.sharing.inviteLink(gid)
        XCTAssertFalse(cloud.zones.isEmpty)
        try await a.sharing.leaveGroup(gid)
        XCTAssertTrue(cloud.zones.isEmpty)
        XCTAssertNil(a.group(gid))
    }

    // MARK: Ending

    func testEndGroupSendsEveryoneOutAndKeepsTheGroupReadOnly() async throws {
        let (a, b, c, gid) = try await threeMembers()
        try await a.sharing.endGroup(gid)
        XCTAssertEqual(a.group(gid)?.remote?.endedReason, .ended)
        await converge([b, c], rounds: 2)
        for p in [b, c] {
            XCTAssertEqual(p.group(gid)?.remote?.endedReason, .ended, "\(p.user)")
            XCTAssertFalse(p.group(gid)!.members.isEmpty, "the group stays on the phone")
        }
        let zones = await b.backend.visibleZones()
        XCTAssertTrue(zones.isEmpty, "B left every share and deleted its zone")
        // A late phone does not bring the group back: it is ended, reconcile does nothing.
        await converge([b], rounds: 2)
        XCTAssertEqual(b.group(gid)?.remote?.role, .member)
        await b.sharing.forgetGroup(gid)
        XCTAssertNil(b.group(gid))
    }

    // MARK: Delete everything

    func testDeleteAllLeavesEveryGroupAndEmptiesMyCloudSpace() async throws {
        let (a, b, c, gid) = try await threeMembers()
        let other = phone("Z")
        let (zg, _) = b.makeGroup(name: "Mine")
        try await b.sharing.shareGroup(zg)
        _ = try await other.sharing.join(try await b.sharing.inviteLink(zg))
        await converge([b, other], rounds: 2)

        try await b.sharing.deleteAllSharedData()
        XCTAssertTrue(b.data.groups.allSatisfy { $0.remote == nil })
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "B" })
        let visible = await b.backend.visibleZones()
        XCTAssertTrue(visible.isEmpty)
        await converge([a, c], rounds: 6)
        XCTAssertEqual(a.group(gid)!.remote!.roster.first { $0.userID == "B" }?.state, .left)
        XCTAssertEqual(b.data.habits.count, 1, "my habits are mine, only the shared data went")
    }

    // MARK: Texts

    func testLeaveConfirmationIsInBothLanguages() {
        let en = L10n.string("Your results in this group will be deleted. The group keeps only an anonymous record of which days the flame grew.", language: .en)
        let zh = L10n.string("Your results in this group will be deleted. The group keeps only an anonymous record of which days the flame grew.", language: .zhHans)
        XCTAssertTrue(en.hasPrefix("Your results"))
        XCTAssertTrue(zh.contains("匿名"))
        XCTAssertNotEqual(zh, en)
    }
}
