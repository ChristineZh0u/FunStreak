import Combine
import XCTest
@testable import FunStreak

/// M6: the app model on top of the sharing logic, with the in-memory cloud.
@MainActor
final class ModelSharingTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private var cloud: InMemoryCloud!
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = Phone.tz
        return c
    }

    override func setUp() { cloud = InMemoryCloud(now: { self.clock.date }) }

    private func model(_ user: String?) -> (AppModel, InMemoryBackend) {
        let backend = cloud.backend(for: user)
        let m = AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: calendar),
                         nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.clock.date }, backend: backend)
        return (m, backend)
    }

    private func settle(_ models: [AppModel], rounds: Int = 6) async {
        for _ in 0..<rounds { for m in models { await m.syncGroups(force: true) } }
    }

    // MARK: Migration from local data

    func testALocalDemoGroupBecomesARealGroupAndSharesMyResults() async throws {
        let (a, backend) = model("A")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let g = a.addGroup(name: "Family", habitIDs: [run.id], demoMembers: ["Sam"])
        let sam = a.group(g.id)!.members.first { $0.name == "Sam" }!.memberID
        a.toggleToday(habit: run.id)
        a.toggleToday(habit: run.id, member: sam)
        await a.refreshCloudStatus()
        XCTAssertTrue(a.canShare)

        let ok = await a.shareGroup(g.id)
        XCTAssertTrue(ok)
        let shared = a.group(g.id)!
        XCTAssertEqual(shared.remote?.role, .owner)
        XCTAssertFalse(shared.isDemo)
        XCTAssertFalse(shared.members.contains { $0.isDemo }, "pretend people are gone")
        XCTAssertFalse(a.data.results.contains { $0.memberID == sam }, "and so are their results")
        XCTAssertEqual(a.data.results.filter { $0.memberID == AppData.meID }.count, 1, "mine stay")
        // My result went to my zone.
        let mine = await backend.records(in: shared.remote!.myZone)
        XCTAssertTrue(mine.contains { $0.kind == Kind.result })
        XCTAssertTrue(mine.contains { $0.kind == Kind.link })
    }

    // MARK: The whole thing through the model

    func testTwoPhonesSeeEachOthersCheckInsAfterInvite() async throws {
        let (a, _) = model("A"), (b, _) = model("B")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let read = b.addHabit(name: "Read", emoji: "📚")
        let g = a.addGroup(name: "Family", habitIDs: [run.id], demoMembers: [])
        await a.refreshCloudStatus(); await b.refreshCloudStatus()
        let shared = await a.shareGroup(g.id)
        XCTAssertTrue(shared)
        cloud.directory[email("B")] = "B"
        let invited = await a.invite(group: g.id, lookup: email("B"))
        XCTAssertEqual(invited, "B")
        let link = try XCTUnwrap(a.group(g.id)?.remote?.hubShareURL.flatMap(URL.init(string:)))
        let joined = await b.acceptInvite(url: link)
        XCTAssertEqual(joined, g.id)
        b.setLinked(group: g.id, habit: read.id, true)         // B links its own, different habit
        await settle([a, b])                                    // no Allow step: being invited is the approval
        XCTAssertEqual(b.group(g.id)?.remote?.role, .member)

        // A checks in on A's phone; B sees it on B's phone, with A's habit name and emoji.
        a.toggleToday(habit: run.id)
        b.toggleToday(habit: read.id)
        await settle([a, b])
        let aID = UserKey.uuid("A"), bID = UserKey.uuid("B")
        let onB = b.group(g.id)!
        XCTAssertEqual(b.chipState(habit: run.id, member: aID, sleep: false), .done)
        XCTAssertEqual(onB.links(of: aID).first?.emoji, "🏃")
        XCTAssertEqual(b.leaderboard(onB).first { $0.member.memberID == aID }?.current, 1)
        XCTAssertEqual(a.leaderboard(a.group(g.id)!).first { $0.member.memberID == bID }?.current, 1)
        XCTAssertEqual(a.group(g.id)!.links(of: bID).first?.name, "Read", "different habits per person")

        // A cannot tick B's habit from A's phone.
        let before = a.data.results.count
        a.toggleToday(habit: read.id, member: bID)
        XCTAssertEqual(a.data.results.count, before)
    }

    // MARK: No iCloud

    func testNoICloudAccountBlocksSharingButNotLocalGroups() async throws {
        let (a, _) = model(nil)
        await a.refreshCloudStatus()
        XCTAssertEqual(a.cloudStatus, .noAccount)
        XCTAssertFalse(a.canShare)
        XCTAssertTrue(a.cloudEnabled)
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let g = a.addGroup(name: "Local", habitIDs: [run.id], demoMembers: ["Sam"])
        XCTAssertNotNil(a.group(g.id), "local groups keep working")
        let ok = await a.shareGroup(g.id)
        XCTAssertFalse(ok)
        XCTAssertNotNil(a.sharingError)
        XCTAssertNil(a.group(g.id)?.remote)
    }

    func testAModelWithoutABackendHasNoSharing() async {
        let m = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime())
        await m.refreshCloudStatus()
        XCTAssertFalse(m.cloudEnabled)
        XCTAssertFalse(m.canShare)
    }

    func testOfflineIsQuiet() async throws {
        let (a, backend) = model("A")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let g = a.addGroup(name: "Family", habitIDs: [run.id], demoMembers: [])
        _ = await a.shareGroup(g.id)
        backend.isOffline = true
        await a.syncGroups(force: true)
        XCTAssertNil(a.sharingError)
        XCTAssertEqual(a.group(g.id)?.remote?.role, .owner)
    }

    // MARK: Account change (review point 21)

    func testSwitchingAccountDropsSharedGroupsButKeepsLocalOnesAndMyHabits() async throws {
        let (a, backend) = model("A")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let shared = a.addGroup(name: "Shared", habitIDs: [run.id], demoMembers: [])
        let local = a.addGroup(name: "Local", habitIDs: [run.id], demoMembers: ["Sam"])
        a.toggleToday(habit: run.id)
        _ = await a.shareGroup(shared.id)
        backend.switchAccount(to: "A2")
        for _ in 0..<100 where a.group(shared.id) != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(a.group(shared.id), "the old account's group is gone from this phone")
        XCTAssertNotNil(a.group(local.id))
        XCTAssertEqual(a.data.habits.count, 1)
        XCTAssertEqual(a.data.results.filter { $0.memberID == AppData.meID }.count, 1)
    }

    // MARK: Invitations

    func testAnUnknownEmailSaysThePersonIsNotOnICloud() async {
        let (a, _) = model("A")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let g = a.addGroup(name: "Family", habitIDs: [run.id], demoMembers: [])
        _ = await a.shareGroup(g.id)
        let id = await a.invite(group: g.id, lookup: "nobody@example.com")
        XCTAssertNil(id)
        XCTAssertEqual(a.sharingError, tr("This person isn't using iCloud with that email or phone. Try another one."))
    }

    func testAForwardedInvitationIsRefusedWithAClearMessage() async throws {
        let (a, _) = model("A"), (c, _) = model("C")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let g = a.addGroup(name: "Family", habitIDs: [run.id], demoMembers: [])
        _ = await a.shareGroup(g.id)
        let link = try XCTUnwrap(a.group(g.id)?.remote?.hubShareURL.flatMap(URL.init(string:)))
        let id = await c.acceptInvite(url: link)
        XCTAssertNil(id)
        XCTAssertTrue(c.data.groups.isEmpty)
        XCTAssertEqual(c.sharingError, tr("This invitation is for someone else. Ask the group owner to invite you."))
    }

    /// Cold launch: iOS hands the share to the scene before the screen exists. The inbox keeps the link, so the screen
    /// still gets it when it starts listening (UNVERIFIED(U26) on a device), and a fresh model accepts it.
    func testColdLaunchAcceptStillJoins() async throws {
        let (a, _) = model("A")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let g = a.addGroup(name: "Family", habitIDs: [run.id], demoMembers: [])
        _ = await a.shareGroup(g.id)
        cloud.directory[email("B")] = "B"
        _ = await a.invite(group: g.id, lookup: email("B"))
        let link = try XCTUnwrap(a.group(g.id)?.remote?.hubShareURL.flatMap(URL.init(string:)))

        ShareLinkInbox.shared.url = link                        // delivered before anyone listens
        var delivered: URL?
        let sub = ShareLinkInbox.shared.$url.compactMap { $0 }.sink { delivered = $0 }
        sub.cancel()
        ShareLinkInbox.shared.url = nil
        XCTAssertEqual(delivered, link)

        let (b, _) = model("B")                                 // a brand-new model, as after launch
        let joined = await b.acceptInvite(url: try XCTUnwrap(delivered))
        XCTAssertEqual(joined, g.id)
        await settle([a, b])
        XCTAssertEqual(b.group(g.id)?.remote?.role, .member)
    }

    func testOldDoorRequestsAreDroppedOnLoad() {
        var d = AppData()
        let door = ZoneRef(name: "door-x", owner: "A")
        let me = ZoneRef(name: "m-x", owner: "B")
        d.groups = [FriendGroup(name: "Old", createdAt: clock.date, createdDay: LocalDay(clock.date, in: Phone.tz), members: [],
                                remote: RemoteGroup(myUserID: "B", ownerUserID: "A", role: .joiner, joinState: .requested,
                                                    myZone: me, myShareURL: "", doorZone: door))]
        let repo = InMemoryRepository()
        try? repo.save(d)
        let m = AppModel(repository: repo, calculator: StreakCalculator(calendar: calendar), nightStore: InMemoryNightStore(),
                         screenTime: NoScreenTime(), now: { self.clock.date }, backend: nil)
        XCTAssertTrue(m.data.groups.isEmpty)
    }

    func testJoiningTheSameGroupTwiceSaysSo() async throws {
        let (a, _) = model("A"), (b, _) = model("B")
        let run = a.addHabit(name: "Run", emoji: "🏃")
        let g = a.addGroup(name: "Family", habitIDs: [run.id], demoMembers: [])
        _ = await a.shareGroup(g.id)
        cloud.directory[email("B")] = "B"
        _ = await a.invite(group: g.id, lookup: email("B"))
        let url = try XCTUnwrap(a.group(g.id)?.remote?.hubShareURL.flatMap(URL.init(string:)))
        let first = await b.acceptInvite(url: url)
        XCTAssertNotNil(first)
        let second = await b.acceptInvite(url: url)
        XCTAssertNil(second)
        XCTAssertEqual(b.sharingError, tr("You are already in this group."))
    }
}
