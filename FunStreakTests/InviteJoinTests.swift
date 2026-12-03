import XCTest
@testable import FunStreak

/// Invite-only groups (§19): the owner invites people on the private hub share; being invited is the approval. Also
/// forged hellos and pointers, removal through the hub, old door records, and the 20-person cap.
final class InviteJoinTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private var cloud: InMemoryCloud!

    override func setUp() { cloud = InMemoryCloud(now: { self.clock.date }) }

    private func phone(_ user: String) -> Phone { Phone(user, cloud: cloud, clock: clock) }

    private func hubURL(_ p: Phone, _ gid: UUID) -> URL { URL(string: p.group(gid)!.remote!.hubShareURL!)! }

    // MARK: The rule

    func testOnlyApprovedPeopleWhoAcceptedTheHubAreAdded() {
        func entry(_ u: UserID, _ s: RosterState) -> RosterEntry {
            RosterEntry(userID: u, name: u, shareURL: "x", state: s, joinedAt: Date(), joinDay: LocalDay(year: 2026, month: 1, day: 1),
                        timeZoneID: "UTC")
        }
        let roster = [entry("A", .approved), entry("B", .approved), entry("C", .approved), entry("D", .pending), entry("E", .removed)]
        let hub = [ParticipantInfo(userID: "B", permission: .readOnly, accepted: true, invited: true),
                   ParticipantInfo(userID: "C", permission: .readOnly, accepted: false, invited: true),   // not accepted yet
                   ParticipantInfo(userID: "D", permission: .readOnly, accepted: true, invited: true),    // not approved yet
                   ParticipantInfo(userID: "E", permission: .readOnly, accepted: true, invited: true)]    // removed
        XCTAssertEqual(JoinDecisionRules.membersToAdd(roster: roster, hubParticipants: hub, owner: "A", me: "B"), ["A"])
        XCTAssertEqual(JoinDecisionRules.membersToAdd(roster: roster, hubParticipants: hub, owner: "A", me: "A"), ["B"])
    }

    // MARK: The whole flow

    func testAnInvitedPersonJoinsWithNoApprovalStep() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, run) = a.makeGroup(done: 3)
        try await a.sharing.shareGroup(gid)
        let hub = a.group(gid)!.remote!.hubZone!
        XCTAssertEqual(cloud.zones[hub]?.share?.publicPermission, SharePermission.none, "nobody gets in by the link alone")

        cloud.directory[email("B")] = "B"
        let added = try await a.sharing.invite(gid, lookup: email("B"))
        XCTAssertEqual(added, "B")
        XCTAssertEqual(cloud.zones[hub]?.share?.participants["B"]?.permission, .readOnly)

        let joined = try await b.sharing.acceptInvite(hubURL(a, gid))
        XCTAssertEqual(joined, gid)
        XCTAssertEqual(b.group(gid)?.name, "Family")
        await converge([a, b])

        XCTAssertEqual(b.group(gid)?.remote?.role, .member)
        XCTAssertEqual(b.group(gid)?.remote?.joinState, .approved)
        XCTAssertEqual(a.member(gid, "B")?.state, .approved)
        XCTAssertEqual(b.member(gid, "A")?.state, .approved)
        XCTAssertEqual(a.member(gid, "B")?.name, "B", "the name B chose, from B's hello")
        // The private inbox did its job and is gone. No door zones exist.
        XCTAssertNil(cloud.zones.keys.first { $0.name.hasPrefix("inbox-") })
        XCTAssertNil(cloud.zones.keys.first { $0.name.hasPrefix("door-") })
        XCTAssertEqual(a.group(gid)?.remote?.inboxes ?? [], [])
        // Both read each other's zones; B sees A's habit and results.
        XCTAssertEqual(Set(a.group(gid)!.remote!.acceptedZones.map(\.owner)), ["B"])
        XCTAssertEqual(Set(b.group(gid)!.remote!.acceptedZones.map(\.owner)), ["A"])
        let aID = UserKey.uuid("A")
        XCTAssertEqual(b.group(gid)!.links(of: aID).map(\.habitID), [run])
        XCTAssertEqual(b.group(gid)!.links(of: aID).first?.emoji, "🏃")
        XCTAssertEqual(b.data.results.filter { $0.memberID == aID }.count, 3)
        XCTAssertEqual(a.group(gid)?.remote?.invitedNames ?? [], [])
    }

    func testAForwardedLinkIsRefused() async throws {
        let a = phone("A"), b = phone("B"), c = phone("C")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        let link = try await invite(b, to: gid, by: a, cloud: cloud)
        // B forwards the link to C, who was not invited.
        do { _ = try await c.sharing.acceptInvite(link); XCTFail("C got in") } catch let e as BackendError { XCTAssertEqual(e, .notInvited) }
        XCTAssertTrue(c.data.groups.isEmpty)
        let visible = await c.backend.visibleZones()
        XCTAssertTrue(visible.isEmpty)
        await converge([a, b])
        XCTAssertNil(a.member(gid, "C"))
    }

    func testMembersAddSomeoneToTheirZoneOnlyAfterTheyAccept() async throws {
        let a = phone("A"), b = phone("B"), c = phone("C")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        try await invite(b, to: gid, by: a, cloud: cloud)

        cloud.directory[email("C")] = "C"
        try await a.sharing.invite(gid, lookup: email("C"))
        await converge([a, b])
        // C is invited but has not opened the link: listed as invited, and nobody shares their zone with C yet.
        XCTAssertEqual(a.group(gid)?.remote?.invitedNames, [email("C")])
        XCTAssertEqual(b.group(gid)?.remote?.invitedNames, [email("C")], "members see who is invited too")
        for p in [a, b] {
            let who = try await p.backend.participants(of: p.group(gid)!.remote!.myZone).map(\.userID)
            XCTAssertFalse(who.contains("C"), "\(p.user) added C before C accepted")
        }

        _ = try await c.sharing.acceptInvite(hubURL(a, gid))
        await converge([a, b, c], rounds: 8)
        for p in [a, b] {
            let who = try await p.backend.participants(of: p.group(gid)!.remote!.myZone).map(\.userID)
            XCTAssertTrue(who.contains("C"), "\(p.user) adds C once C accepted")
        }
        XCTAssertEqual(c.group(gid)?.remote?.role, .member)
        XCTAssertEqual(Set(c.group(gid)!.remote!.acceptedZones.map(\.owner)), ["A", "B"])
        for p in [a, b, c] { XCTAssertEqual(p.group(gid)?.members.filter { $0.state == .approved }.count, 3, "\(p.user)") }
        XCTAssertEqual(a.group(gid)?.remote?.invitedNames ?? [], [])
    }

    func testOnlyTheOwnerCanInvite() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        try await invite(b, to: gid, by: a, cloud: cloud)
        cloud.directory[email("C")] = "C"
        do { try await b.sharing.invite(gid, lookup: email("C")); XCTFail() } catch let e as SharingError { XCTAssertEqual(e, .notOwner) }
        // Not even straight on the backend: the server only lets the owner add people.
        let hub = b.group(gid)!.remote!.hubZone!
        do { try await b.backend.addParticipant(lookup: email("C"), to: hub, permission: .readOnly); XCTFail() }
        catch let e as BackendError { XCTAssertEqual(e, .notOwner(hub)) }
        XCTAssertNil(cloud.zones[hub]?.share?.participants["C"])
    }

    func testAnUnknownEmailFails() async throws {
        let a = phone("A")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        do { try await a.sharing.invite(gid, lookup: "nobody@example.com"); XCTFail() }
        catch let e as BackendError { XCTAssertEqual(e, .lookupFailed("nobody@example.com")) }
    }

    func testAGroupHoldsTwentyPeople() async throws {
        let a = phone("A")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        a.update { d in
            let i = d.groups.firstIndex { $0.id == gid }!
            for n in 1..<GroupSharing.maxMembers {
                d.groups[i].remote!.roster.append(RosterEntry(userID: "U\(n)", name: "U\(n)", shareURL: "x", state: .approved,
                                                              joinedAt: clock.date, joinDay: a.today, timeZoneID: "UTC"))
            }
        }
        cloud.directory[email("B")] = "B"
        do { try await a.sharing.invite(gid, lookup: email("B")); XCTFail() } catch let e as SharingError { XCTAssertEqual(e, .groupFull) }
    }

    // MARK: Removing

    func testRemovingSomeoneFromTheHubRemovesThemFromEveryZone() async throws {
        let a = phone("A"), b = phone("B"), c = phone("C")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        try await invite(b, to: gid, by: a, cloud: cloud)
        try await invite(c, to: gid, by: a, cloud: cloud, with: [b])
        // The owner takes C off the hub in Apple's sharing sheet (not through the app's Remove button).
        try await a.backend.removeParticipant("C", from: a.group(gid)!.remote!.hubZone!)
        await converge([a, b, c], rounds: 8)
        XCTAssertEqual(a.group(gid)!.remote!.roster.first { $0.userID == "C" }?.state, .removed)
        for p in [a, b] {
            let who = try await p.backend.participants(of: p.group(gid)!.remote!.myZone).map(\.userID)
            XCTAssertFalse(who.contains("C"), "\(p.user) still shares with C")
        }
        XCTAssertEqual(c.group(gid)?.remote?.endedReason, .removed)
    }

    func testAnInviteRemovedBeforeAcceptingKeepsThePersonOut() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        cloud.directory[email("B")] = "B"
        try await a.sharing.invite(gid, lookup: email("B"))
        try await a.backend.removeParticipant("B", from: a.group(gid)!.remote!.hubZone!)
        do { _ = try await b.sharing.acceptInvite(hubURL(a, gid)); XCTFail() } catch let e as BackendError { XCTAssertEqual(e, .notInvited) }
        XCTAssertTrue(b.data.groups.isEmpty)
    }

    // MARK: Old public doors (before invite-only)

    func testOldDoorRecordsAreIgnoredAndTheDoorIsDeleted() async throws {
        let a = phone("A"), m = phone("M")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        // An old public door with a join request in it, from before the update.
        let door = try await a.backend.ensureZone("door-\(gid.uuidString.lowercased())-1")
        let link = try await a.backend.createShare(zone: door, publicPermission: .readWrite, title: "door")
        let doorAtM = try await m.backend.acceptShare(link)
        let old = JoinRequest(userID: "M", name: "M", shareURL: "https://fake.icloud/share/old", timeZoneID: Phone.tz.identifier)
        try await m.backend.save([RecordDraft(zone: doorAtM, name: "request-M", kind: "joinRequest", payload: SharedCodec.encode(old))])
        a.update { d in d.groups[d.groups.firstIndex { $0.id == gid }!].remote!.doorZones = [door] }

        await converge([a], rounds: 2)
        XCTAssertNil(cloud.zones[door], "the owner deleted the old door")
        XCTAssertEqual(a.group(gid)?.remote?.doorZones, [])
        XCTAssertFalse(a.group(gid)!.remote!.roster.contains { $0.userID == "M" }, "the old request was ignored")
    }

    func testAnOldPendingDoorRequestIsDropped() async throws {
        let b = phone("B")
        let me = try await b.backend.ensureZone("m-old")
        b.update { d in
            d.groups.append(FriendGroup(name: "Old", createdAt: self.clock.date, createdDay: b.today, members: [],
                                        remote: RemoteGroup(myUserID: "B", ownerUserID: "A", role: .joiner, joinState: .requested,
                                                            myZone: me, myShareURL: "", doorZone: ZoneRef(name: "door-x", owner: "A"))))
        }
        await converge([b], rounds: 1)
        XCTAssertTrue(b.data.groups.isEmpty)
    }

    func testAnOldPublicLinkIsNotAGroupInvite() async throws {
        let a = phone("A"), b = phone("B")
        let door = try await a.backend.ensureZone("door-x")
        let link = try await a.backend.createShare(zone: door, publicPermission: .readWrite, title: "door")
        do { _ = try await b.sharing.acceptInvite(link); XCTFail() } catch let e as SharingError { XCTAssertEqual(e, .notAGroupInvite) }
        XCTAssertTrue(b.data.groups.isEmpty)
    }

    // MARK: Forgery (review points 18 and 19)

    /// B accepted, and the owner's phone opened B's inbox. B then writes into it by hand instead of letting the app do it.
    private func invitedWithInbox() async throws -> (Phone, Phone, UUID, ZoneRef) {
        let a = phone("A"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        cloud.directory[email("B")] = "B"
        try await a.sharing.invite(gid, lookup: email("B"))
        _ = try await b.backend.acceptShare(hubURL(a, gid))
        await converge([a], rounds: 1)
        let entry = try XCTUnwrap(a.group(gid)!.remote!.roster.first { $0.userID == "B" })
        XCTAssertEqual(entry.state, .pending)
        let inbox = try await b.backend.acceptShare(URL(string: try XCTUnwrap(entry.inboxURL))!)
        return (a, b, gid, inbox)
    }

    func testAHelloInSomeoneElsesNameIsIgnored() async throws {
        let (a, b, gid, inbox) = try await invitedWithInbox()
        let fake = JoinRequest(userID: "C", name: "C", shareURL: "https://fake.icloud/share/1-x", timeZoneID: Phone.tz.identifier)
        try await b.backend.save([RecordDraft(zone: inbox, name: Names.hello("C"), kind: Kind.hello, payload: SharedCodec.encode(fake))])
        await converge([a], rounds: 2)
        XCTAssertEqual(a.member(gid, "B")?.state, .pending)
        XCTAssertNil(a.member(gid, "C"))
    }

    func testAPointerToSomeoneElsesZoneIsRefused() async throws {
        let (a, b, gid, inbox) = try await invitedWithInbox()
        let victim = phone("V")
        let vz = try await victim.backend.ensureZone("victims-zone")
        let victimURL = try await victim.backend.createShare(zone: vz, publicPermission: .readOnly, title: "v")
        let hello = JoinRequest(userID: "B", name: "B", shareURL: victimURL.absoluteString, timeZoneID: Phone.tz.identifier)
        try await b.backend.save([RecordDraft(zone: inbox, name: Names.hello("B"), kind: Kind.hello, payload: SharedCodec.encode(hello))])
        await converge([a], rounds: 3)
        XCTAssertEqual(a.member(gid, "B")?.state, .approved)
        XCTAssertTrue(a.group(gid)!.remote!.acceptedZones.isEmpty, "never accepted a zone B does not own")
        let visible = await a.backend.visibleZones()
        XCTAssertFalse(visible.contains(vz))
    }

    func testAnInviteeCannotWriteIntoTheHub() async throws {
        let (a, b, gid, _) = try await invitedWithInbox()
        let hub = a.group(gid)!.remote!.hubZone!
        let forged = RosterEntry(userID: "B", name: "B", shareURL: "x", state: .approved, joinedAt: clock.date, joinDay: a.today,
                                 timeZoneID: "UTC")
        do {
            try await b.backend.save([RecordDraft(zone: hub, name: Names.roster("B"), kind: Kind.roster, payload: SharedCodec.encode(forged))])
            XCTFail("a read-only invitee wrote into the hub")
        } catch let e as BackendError { XCTAssertEqual(e, .permissionDenied(hub)) }
    }

    // MARK: Sharing my data

    func testHistoryHiddenWhenShowHistoryIsOff() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, run) = a.makeGroup(done: 5)
        a.update { d in
            let i = d.groups.firstIndex { $0.id == gid }!
            let l = d.groups[i].links.firstIndex { $0.habitID == run }!
            d.groups[i].links[l].showHistory = false
        }
        try await a.sharing.shareGroup(gid)
        try await invite(b, to: gid, by: a, cloud: cloud)
        // A joined today, so only today's result may be shared, not the four days before.
        XCTAssertEqual(b.data.results.filter { $0.memberID == UserKey.uuid("A") }.map(\.day), [a.today])
        XCTAssertEqual(a.data.results.count, 5, "A keeps everything locally")
    }

    func testOnlyChangedRecordsAreSentAgain() async throws {
        let a = phone("A")
        let (gid, _) = a.makeGroup(done: 3)
        try await a.sharing.shareGroup(gid)
        let zone = a.group(gid)!.remote!.myZone
        let before = await a.backend.records(in: zone).map(\.modifiedAt)
        clock.advance(days: 1)
        try await a.sharing.publishMine(gid)
        let after = await a.backend.records(in: zone)
        let untouched = after.filter { $0.kind == Kind.result }.allSatisfy { before.contains($0.modifiedAt) }
        XCTAssertTrue(untouched)
    }
}
