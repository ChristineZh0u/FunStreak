import XCTest
@testable import FunStreak

/// M4: invite, door, pending joiners, Allow / Decline, forged requests and pointers.
final class InviteJoinTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private var cloud: InMemoryCloud!

    override func setUp() { cloud = InMemoryCloud(now: { self.clock.date }) }

    private func phone(_ user: String) -> Phone { Phone(user, cloud: cloud, clock: clock) }

    // MARK: Decision rules

    func testEarliestBallotDecidesAndTiesAreNo() {
        let t = Date(timeIntervalSince1970: 100)
        XCTAssertNil(JoinDecisionRules.decide([]))
        XCTAssertEqual(JoinDecisionRules.decide([.init(by: "A", at: t, allow: true)]), true)
        XCTAssertEqual(JoinDecisionRules.decide([.init(by: "A", at: t.addingTimeInterval(5), allow: true),
                                                 .init(by: "B", at: t, allow: false)]), false)
        XCTAssertEqual(JoinDecisionRules.decide([.init(by: "A", at: t, allow: true), .init(by: "B", at: t, allow: false)]), false)
    }

    func testVoteIsValidOnlyInTheZoneOfAnApprovedMemberAndInTheirOwnName() {
        func record(zoneOwner: String, creator: String, modifier: String) -> BackendRecord {
            BackendRecord(zone: ZoneRef(name: "z", owner: zoneOwner), name: "n", kind: Kind.approval, payload: Data(),
                          creator: creator, lastModifiedBy: modifier, modifiedAt: Date())
        }
        let approved: Set<UserID> = ["A", "B"]
        let vote = Vote(userID: "X", by: "B", at: Date())
        XCTAssertTrue(JoinDecisionRules.isValidVote(record: record(zoneOwner: "B", creator: "B", modifier: "B"), vote: vote, approved: approved))
        XCTAssertFalse(JoinDecisionRules.isValidVote(record: record(zoneOwner: "X", creator: "X", modifier: "X"), vote: Vote(userID: "X", by: "X", at: Date()), approved: approved), "not approved")
        XCTAssertFalse(JoinDecisionRules.isValidVote(record: record(zoneOwner: "B", creator: "B", modifier: "B"), vote: Vote(userID: "X", by: "A", at: Date()), approved: approved), "named someone else")
        XCTAssertFalse(JoinDecisionRules.isValidVote(record: record(zoneOwner: "B", creator: "B", modifier: "A"), vote: vote, approved: approved), "edited by someone else")
    }

    // MARK: The whole flow

    func testCreateInviteJoinApprove() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, run) = a.makeGroup(done: 3)
        try await a.sharing.shareGroup(gid)
        let link = try await a.sharing.inviteLink(gid)

        let joined = try await b.sharing.join(link)
        XCTAssertEqual(joined, gid)
        XCTAssertEqual(b.group(gid)?.remote?.role, .joiner)
        XCTAssertEqual(b.group(gid)?.members.first?.state, .pending)
        XCTAssertEqual(b.group(gid)?.name, "Family")

        // Before anyone lets B in, B sees the door and its own zone, nothing else.
        let zonesB = await b.backend.visibleZones()
        XCTAssertFalse(zonesB.contains { $0.name.hasPrefix("hub-") })
        XCTAssertFalse(zonesB.contains { $0.name.hasPrefix("m-") && $0.owner == "A" })

        await converge([a, b], rounds: 2)
        // A sees B waiting.
        let pending = a.group(gid)?.members.first { $0.userID == "B" }
        XCTAssertEqual(pending?.state, .pending)
        XCTAssertEqual(b.group(gid)?.remote?.joinState, .requested)

        try await a.sharing.approve(gid, user: "B")
        await converge([a, b])

        // The door was deleted once B read the decision (not closed with publicPermission = .none, review point 1).
        XCTAssertTrue(a.group(gid)!.remote!.doorZones.isEmpty)
        XCTAssertNil(cloud.zones.keys.first { $0.name.hasPrefix("door-") })

        XCTAssertEqual(b.group(gid)?.remote?.role, .member)
        XCTAssertEqual(b.group(gid)?.remote?.joinState, .approved)
        XCTAssertEqual(b.member(gid, "A")?.state, .approved)
        XCTAssertEqual(a.member(gid, "B")?.state, .approved)
        // Both sides can read each other's zones.
        XCTAssertEqual(Set(a.group(gid)!.remote!.acceptedZones.map(\.owner)), ["B"])
        XCTAssertEqual(Set(b.group(gid)!.remote!.acceptedZones.map(\.owner)), ["A"])
        // B sees A's linked habit and results, under A's stable member ID.
        let aID = UserKey.uuid("A")
        let links = b.group(gid)!.links(of: aID)
        XCTAssertEqual(links.map(\.habitID), [run])
        XCTAssertEqual(links.first?.name, "Run")
        XCTAssertEqual(links.first?.emoji, "🏃")
        XCTAssertEqual(b.data.results.filter { $0.memberID == aID }.count, 3)
        // B's name as A sees it.
        XCTAssertEqual(a.member(gid, "B")?.name, "B")
    }

    func testDeclineKeepsThePersonOut() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2)
        try await a.sharing.decline(gid, user: "B")
        await converge([a, b])
        XCTAssertEqual(b.group(gid)?.remote?.joinState, .declined)
        XCTAssertEqual(b.group(gid)?.remote?.role, .joiner)
        let hubZone = a.group(gid)!.remote!.hubZone!
        let people = try await a.backend.participants(of: hubZone)
        XCTAssertTrue(people.isEmpty)
        XCTAssertFalse(a.group(gid)!.members.contains { $0.userID == "B" })
    }

    func testAnApprovedMemberCanLetSomeoneInNotOnlyTheOwner() async throws {
        let a = phone("A"), b = phone("B"), c = phone("C")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2)
        try await a.sharing.approve(gid, user: "B")
        await converge([a, b])

        _ = try await c.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b, c], rounds: 2)
        XCTAssertEqual(b.member(gid, "C")?.state, .pending, "members see who is waiting")
        try await b.sharing.approve(gid, user: "C")          // B, not the owner
        await converge([a, b, c], rounds: 8)

        XCTAssertEqual(c.group(gid)?.remote?.role, .member)
        for p in [a, b, c] {
            XCTAssertEqual(p.group(gid)?.members.filter { $0.state == .approved }.count, 3, "\(p.user) sees 3 people")
        }
        // Everyone reads everyone.
        XCTAssertEqual(Set(c.group(gid)!.remote!.acceptedZones.map(\.owner)), ["A", "B"])
    }

    func testTwoPhonesAddingTheSamePersonIsHarmless() async throws {
        let a = phone("A"), b = phone("B"), c = phone("C")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2)
        try await a.sharing.approve(gid, user: "B")
        await converge([a, b])
        _ = try await c.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b, c], rounds: 2)
        try await a.sharing.approve(gid, user: "C")
        try await b.sharing.approve(gid, user: "C")
        await converge([a, b, c], rounds: 8)
        let people = try await a.backend.participants(of: a.group(gid)!.remote!.myZone)
        XCTAssertEqual(Set(people.map(\.userID)), ["B", "C"])
        XCTAssertEqual(people.count, 2)
    }

    // MARK: Forgery (review points 18 and 19)

    func testSomeoneElsesNameOnAJoinRequestIsIgnored() async throws {
        let a = phone("A"), b = phone("B"), mallory = phone("M")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        let link = try await a.sharing.inviteLink(gid)
        // Mallory gets in through the open door and files a request in B's name.
        let door = try await mallory.backend.acceptShare(link)
        let fake = JoinRequest(userID: "B", name: "B", shareURL: "https://fake.icloud/share/1-x", timeZoneID: Phone.tz.identifier)
        try await mallory.backend.save([RecordDraft(zone: door, name: Names.request("B"), kind: Kind.joinRequest, payload: SharedCodec.encode(fake))])
        await converge([a], rounds: 2)
        XCTAssertFalse(a.group(gid)!.remote!.roster.contains { $0.userID == "B" })
        _ = b
    }

    func testOverwritingAnotherPersonsRequestIsIgnored() async throws {
        let a = phone("A"), b = phone("B"), mallory = phone("M")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        let link = try await a.sharing.inviteLink(gid)
        _ = try await b.sharing.join(link)
        // Both got in before the door closed. Mallory rewrites B's request.
        let door = try await mallory.backend.acceptShare(link)
        try await mallory.backend.sync()
        let evil = JoinRequest(userID: "B", name: "B", shareURL: "https://fake.icloud/share/evil", timeZoneID: Phone.tz.identifier)
        try await mallory.backend.save([RecordDraft(zone: door, name: Names.request("B"), kind: Kind.joinRequest, payload: SharedCodec.encode(evil))])
        await converge([a], rounds: 2)
        XCTAssertFalse(a.group(gid)!.remote!.roster.contains { $0.userID == "B" }, "the record was last changed by someone other than its creator")
    }

    func testAJoinerCannotApproveItselfThroughTheDoor() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        let door = b.group(gid)!.remote!.doorZone!
        let hubURL = a.group(gid)!.remote!.hubShareURL!
        // B writes an "approved" decision for itself into the door zone, which B may write to.
        let forged = Decision(userID: "B", approved: true, hubURL: hubURL)
        try await b.backend.save([RecordDraft(zone: door, name: Names.decision("B"), kind: Kind.decision, payload: SharedCodec.encode(forged))])
        try await b.sharing.reconcileGroup(gid)
        XCTAssertEqual(b.group(gid)?.remote?.role, .joiner)
        let zones = await b.backend.visibleZones()
        XCTAssertFalse(zones.contains { $0.name.hasPrefix("hub-") })
    }

    func testAVoteFromSomeoneNotInTheGroupDoesNotCount() async throws {
        let a = phone("A"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2)
        // B (still pending) votes for itself in its own zone.
        try await b.backend.save([RecordDraft(zone: b.group(gid)!.remote!.myZone, name: Names.approval("B"), kind: Kind.approval,
                                              payload: SharedCodec.encode(Vote(userID: "B", by: "B", at: clock.date)))])
        await converge([a, b])
        XCTAssertEqual(a.member(gid, "B")?.state, .pending)
        XCTAssertEqual(b.group(gid)?.remote?.role, .joiner)
    }

    func testAPointerToSomeoneElsesZoneIsRefused() async throws {
        let a = phone("A"), victim = phone("V"), b = phone("B")
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        // The victim has a zone with a private share of their own.
        let vz = try await victim.backend.ensureZone("victims-zone")
        let victimURL = try await victim.backend.createShare(zone: vz, publicPermission: .readOnly, title: "v")
        // B asks to join, but its request points at the victim's share instead of its own member zone.
        let door = try await b.backend.acceptShare(try await a.sharing.inviteLink(gid))
        let req = JoinRequest(userID: "B", name: "B", shareURL: victimURL.absoluteString, timeZoneID: Phone.tz.identifier)
        try await b.backend.save([RecordDraft(zone: door, name: Names.request("B"), kind: Kind.joinRequest, payload: SharedCodec.encode(req))])
        await converge([a], rounds: 2)
        try await a.sharing.approve(gid, user: "B")
        await converge([a], rounds: 3)
        XCTAssertEqual(a.member(gid, "B")?.state, .approved)
        XCTAssertTrue(a.group(gid)!.remote!.acceptedZones.isEmpty, "never accepted a zone B does not own")
        let visible = await a.backend.visibleZones()
        XCTAssertFalse(visible.contains(vz), "left the victim's share again")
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
        _ = try await b.sharing.join(try await a.sharing.inviteLink(gid))
        await converge([a, b], rounds: 2)
        try await a.sharing.approve(gid, user: "B")
        await converge([a, b])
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
        // The heartbeat changes with the day; the results did not change, so they were not rewritten.
        let untouched = after.filter { $0.kind == Kind.result }.allSatisfy { before.contains($0.modifiedAt) }
        XCTAssertTrue(untouched)
    }
}
