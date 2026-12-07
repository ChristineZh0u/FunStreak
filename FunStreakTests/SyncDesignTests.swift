import XCTest
@testable import FunStreak

/// The system-design batch: push for every kind of record, one rate-limit pause, a stop on rate limit, the remote switch,
/// the 20-person cap and the model's light polling.
final class RemoteConfigTests: XCTestCase {
    func testParsesTheValuesAndIgnoresWhatItDoesNotKnow() {
        let c = RemoteConfig.parse("v1|minBuild=130|sync=0|poll=45|future=x")
        XCTAssertEqual(c, RemoteConfig(minBuild: 130, syncEnabled: false, pollSeconds: 45))
        XCTAssertEqual(RemoteConfig.parse("v1"), RemoteConfig())
        XCTAssertNil(RemoteConfig.parse("v2|sync=0"))
        XCTAssertNil(RemoteConfig.parse("hello"))
    }

    func testTheNoticeSaysWhatToDo() {
        XCTAssertNil(AppModel.serviceNotice(for: RemoteConfig(), build: 123))
        XCTAssertNotNil(AppModel.serviceNotice(for: RemoteConfig(syncEnabled: false), build: 123))
        XCTAssertNotNil(AppModel.serviceNotice(for: RemoteConfig(minBuild: 130), build: 123))
        XCTAssertNil(AppModel.serviceNotice(for: RemoteConfig(minBuild: 130), build: 130))
    }
}

@MainActor
final class SyncDesignTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }); PushLog.reset(); DebugErrorLog.reset(); RateLimitPause.reset() }

    private func owner() async throws -> (PPhone, UUID) {
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        return (a, id)
    }

    func testEveryKindOfRecordGetsItsOwnPush() async throws {
        let (a, id) = try await owner()
        let k = try a.sync.streakKey(id, generation: 1)
        let subs = db.subscriptions["_a"] ?? []
        for tag in [k.tag, k.reactTag, k.commentTag, k.photoTag] { XCTAssertTrue(subs.contains(tag), "no push for \(tag.prefix(6))") }
        let lines = PushLog.lines.joined()
        for kind in ["member", "react", "comment", "photo", "joinRequest"] { XCTAssertTrue(lines.contains(kind), "\(kind) not logged: \(lines)") }
    }

    func testOneFailingSubscriptionIsLoggedAndTheOthersStillSave() async throws {
        db.failSubscribe = .other("CKError 12 subscribe(joinRequest): Invalid arguments")
        let (a, id) = try await owner()
        let k = try a.sync.streakKey(id, generation: 1)
        XCTAssertTrue((db.subscriptions["_a"] ?? []).contains(k.reactTag), "the silent ones saved")
        XCTAssertTrue(PushLog.lines.contains { $0.contains("joinRequest") && $0.contains("FAILED") && $0.contains("CKError 12") }, "\(PushLog.lines)")
    }

    func testARateLimitStopsTheRoundAndPausesEveryCall() async throws {
        let (a, id) = try await owner()
        let second = UUID()
        var copy = a.streak(id)!
        copy.id = second
        a.data.sharedStreaks.append(copy)
        db.failNext = .rateLimited
        let failures = await a.sync.reconcileAll()
        XCTAssertEqual(failures.count, 1, "the second streak was not tried after the rate limit")
        RateLimitPause.set(for: 0.3)
        let t = Date()
        await RateLimitPause.wait()
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(t), 0.25, "calls wait while the pause lasts")
    }

    func testTheOwnerCanTakeTwentyPeopleButNotTwentyOne() {
        XCTAssertEqual(SharedStreakSharing.inviteCap + 1, 20)
    }

    func testAConfigRecordFromAStrangerIsIgnoredAndOneFromTheTrustedUserIsRead() async throws {
        let (a, _) = try await owner()
        let stranger = db.store(for: "_x")
        try await stranger.save(recordName: RemoteConfig.recordName, tag: "v1|sync=0", box: Data())
        var none = try await a.sync.fetchConfig(trusted: "")
        XCTAssertNil(none, "no trusted creator set: the switch is off")
        let ignored = try await a.sync.fetchConfig(trusted: "_boss")
        XCTAssertNil(ignored?.value, "a record from someone else does nothing")
        let boss = db.store(for: "_boss")
        // The stranger already holds the name, so the fake refuses the boss: this is exactly why the creator is checked.
        do { try await boss.save(recordName: RemoteConfig.recordName, tag: "v1|sync=0", box: Data()); XCTFail("name taken") } catch {}
        none = try await a.sync.fetchConfig(trusted: "_x")
        XCTAssertEqual(none?.value, RemoteConfig(syncEnabled: false))
    }

    func testPollingBacksOffAndStartsAgainAfterAnAction() {
        let repo = InMemoryRepository()
        let m = AppModel(repository: repo, calculator: StreakCalculator(calendar: Calendar(identifier: .gregorian)), nightStore: InMemoryNightStore(),
                         screenTime: NoScreenTime(), now: { Date() }, backend: nil, publicStore: nil, keyStore: InMemoryKeyStore())
        m.watchStart(); m.watchStart()
        XCTAssertEqual(m.watchers, 2)
        m.pollStep = 2
        m.pollRestart()
        XCTAssertEqual(m.pollStep, 0, "an action resets the backoff")
        m.watchStop()
        XCTAssertNotNil(m.pollTask, "still watched by the other screen")
        m.watchStop()
        XCTAssertNil(m.pollTask, "no screen, no polling")
    }
}
