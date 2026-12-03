import XCTest
@testable import FunStreak

/// Which leave / delete buttons a group shows, and deleting a group nobody else is in.
final class GroupActionsTests: XCTestCase {
    private func buttons(_ role: RemoteGroup.Role?, others: Int = 0, pending: Int = 0, ended: Bool = false) -> [GroupAction] {
        GroupActions.buttons(role: role, acceptedOthers: others, pendingInvites: pending, ended: ended)
    }

    func testEveryCase() {
        XCTAssertEqual(buttons(nil), [.delete], "a local group, never shared")
        XCTAssertEqual(buttons(nil, others: 3), [.delete], "pretend people do not make a local group shared")
        XCTAssertEqual(buttons(.owner), [.delete], "shared, but I am the only one in")
        XCTAssertEqual(buttons(.owner, pending: 2), [.delete], "invites pending, nobody joined: Delete also cancels them")
        XCTAssertEqual(buttons(.member), [.delete], "a member left alone")
        XCTAssertEqual(buttons(.owner, others: 1), [.leave, .end], "owner with others: hand over, or end for everyone")
        XCTAssertEqual(buttons(.owner, others: 2, pending: 1), [.leave, .end])
        XCTAssertEqual(buttons(.member, others: 1), [.leave])
        XCTAssertEqual(buttons(.owner, others: 2, ended: true), [.removeFromPhone], "ended: read-only copy")
        XCTAssertEqual(buttons(.member, others: 2, ended: true), [.removeFromPhone], "removed from the group")
        XCTAssertEqual(buttons(nil, ended: true), [.removeFromPhone])
    }

    func testDeletingAsTheSoleOwnerRevokesInvitesAndRemovesTheHub() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cloud = InMemoryCloud(now: { clock.date })
        let a = Phone("A", cloud: cloud, clock: clock), b = Phone("B", cloud: cloud, clock: clock)
        let (gid, _) = a.makeGroup()
        try await a.sharing.shareGroup(gid)
        cloud.directory[email("B")] = "B"
        try await a.sharing.invite(gid, lookup: email("B"))          // invited, not joined yet
        let hub = try XCTUnwrap(a.group(gid)?.remote?.hubZone)
        let link = try XCTUnwrap(a.group(gid)?.remote?.hubShareURL.flatMap(URL.init(string:)))

        try await a.sharing.deleteGroup(gid)

        XCTAssertTrue(cloud.removedParticipants.contains { $0.zone == hub && $0.user == "B" }, "the pending invite was cancelled")
        XCTAssertNil(cloud.zones[hub], "the hub is gone")
        XCTAssertNil(cloud.zones.keys.first { $0.owner == "A" }, "every zone A made for the group is gone")
        XCTAssertNil(a.group(gid), "gone from the phone")
        do { _ = try await b.sharing.acceptInvite(link); XCTFail("the invitation still worked") } catch {}
        XCTAssertTrue(b.data.groups.isEmpty)
    }
}
