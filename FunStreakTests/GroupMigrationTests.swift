import XCTest
@testable import FunStreak

/// A repository whose saves can be made to fail (low disk, file protection).
final class SwitchableRepository: FunStreakRepository {
    var stored = AppData()
    var failSaves = false
    func load() throws -> AppData { stored }
    func save(_ data: AppData) throws {
        if failSaves { throw CocoaError(.fileWriteOutOfSpace) }
        stored = data
    }
}

/// M5a + M5c: people-groups move out. A verified backup first, one Yes/No for real groups, a resumable cloud step
/// that only drops a group once iCloud let go of it (docs/MIGRATION_REVIEW_M5a.md).
@MainActor
final class GroupMigrationTests: XCTestCase {
    private var dir: URL!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var clock: TestClock!
    private static let tz = TimeZone(identifier: "America/Los_Angeles")!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("migration-\(UUID().uuidString)")
        clock = TestClock(start)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private var day: LocalDay { LocalDay(start, in: Self.tz) }

    private func model(_ data: AppData, backend: SharingBackend? = nil, repo: SwitchableRepository = SwitchableRepository()) -> AppModel {
        repo.stored = data
        var c = Calendar(identifier: .gregorian); c.timeZone = Self.tz
        let clock = self.clock!
        return AppModel(repository: repo, calculator: StreakCalculator(calendar: c), nightStore: InMemoryNightStore(),
                        screenTime: NoScreenTime(), now: { clock.date }, backend: backend)
    }

    private func me() -> Membership {
        Membership(memberID: AppData.meID, name: "Me", joinedAt: start, joinDay: day, timeZoneID: "UTC")
    }

    /// A pretend group with one pretend person, and a real group that only has a placeholder cloud link.
    private func data() -> AppData {
        let read = Habit(name: "Read", emoji: "📖")
        let pal = Membership(memberID: UUID(), name: "Pal", joinedAt: start, joinDay: day, isDemo: true, timeZoneID: "UTC")
        let local = FriendGroup(name: "Pretend", createdAt: start, createdDay: day, members: [me(), pal],
                                links: [GroupLink(memberID: AppData.meID, habitID: read.id, isSleep: false, linkedDay: day)], isDemo: true)
        var cloudGroup = FriendGroup(name: "Real", createdAt: start, createdDay: day, members: [me()])
        cloudGroup.remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner, myZone: ZoneRef(name: "m-x", owner: "me"),
                                        myShareURL: "https://fake.icloud/share/secret")
        let results = [DayResult(memberID: AppData.meID, habitID: read.id, day: day, status: .done, updatedAt: start, timeZoneID: "UTC"),
                       DayResult(memberID: pal.memberID, habitID: read.id, day: day, status: .done, updatedAt: start, timeZoneID: "UTC")]
        return AppData(habits: [read], groups: [local, cloudGroup], results: results)
    }

    private func entry(_ user: UserID) -> RosterEntry {
        RosterEntry(userID: user, name: user == "me" ? "Me" : "Pal", shareURL: "", state: .approved, joinedAt: start,
                    joinDay: day, timeZoneID: "UTC")
    }

    /// A real old group in the fake cloud. Owner: my zone and hub, plus a zone of each other person that I accepted.
    /// Member: pal's hub, my zone, pal's zone. `myZoneOwner` lets a test make my zone one I cannot delete.
    private func cloudGroup(_ cloud: InMemoryCloud, _ mine: InMemoryBackend, owner: Bool, others: [UserID],
                            myZoneOwner: UserID? = nil) async throws -> FriendGroup {
        var accepted: [ZoneRef] = []
        for u in others {
            let b = cloud.backend(for: u)
            let z = try await b.ensureZone("m-\(u)")
            accepted.append(try await mine.acceptShare(try await b.createShare(zone: z, publicPermission: .readOnly, title: "")))
        }
        let hub: ZoneRef
        if owner {
            hub = try await mine.ensureZone("hub-o")
            _ = try await mine.createShare(zone: hub, publicPermission: .readOnly, title: "")
        } else {
            let pal = cloud.backend(for: others[0])
            let z = try await pal.ensureZone("hub-p")
            hub = try await mine.acceptShare(try await pal.createShare(zone: z, publicPermission: .readOnly, title: ""))
        }
        let myZone: ZoneRef
        if let myZoneOwner { myZone = try await cloud.backend(for: myZoneOwner).ensureZone("m-me") } else { myZone = try await mine.ensureZone("m-me") }
        try await mine.sync()
        var g = FriendGroup(name: "Real", createdAt: start, createdDay: day, members: [me()])
        g.remote = RemoteGroup(myUserID: "me", ownerUserID: owner ? "me" : others[0], role: owner ? .owner : .member, hubZone: hub,
                               myZone: myZone, myShareURL: "", acceptedZones: accepted, roster: [entry("me")] + others.map(entry))
        return g
    }

    // MARK: The backup

    func testTheBackupHoldsEveryGroupWithoutLinksOrICloudIDs() throws {
        var d = data()
        d.groups[1].members[0].userID = "me"
        let url = try GroupMigration.writeBackup(d, to: dir, now: start)
        let backup = try JSONDecoder().decode(GroupsBackup.self, from: Data(contentsOf: url))
        XCTAssertEqual(backup.groups.map(\.name), ["Pretend", "Real"])
        XCTAssertEqual(backup.otherResults.count, 1, "the pretend person's result is in the copy")
        XCTAssertTrue(backup.groups.allSatisfy { $0.remote == nil }, "no share links or iCloud ids")
        XCTAssertTrue(backup.groups.flatMap(\.members).allSatisfy { $0.userID == nil })
        XCTAssertFalse(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("secret"))
        XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertTrue(url.lastPathComponent.hasPrefix("groups-backup-"))
        XCTAssertNotEqual(try GroupMigration.writeBackup(d, to: dir, now: start), url, "two copies in one second do not collide")
    }

    func testABrokenOrDifferentBackupFailsTheCheck() throws {
        let d = data()
        let url = try GroupMigration.writeBackup(d, to: dir, now: start)
        let good = GroupMigration.contents(of: d, now: start)
        XCTAssertNoThrow(try GroupMigration.verify(url, expected: good))
        var changed = good
        changed.groups[0].links = []
        XCTAssertThrowsError(try GroupMigration.verify(url, expected: changed), "a dropped link is caught")
        let raw = try Data(contentsOf: url)
        try raw.prefix(raw.count / 2).write(to: url)
        XCTAssertThrowsError(try GroupMigration.verify(url, expected: good), "a cut-off file is caught")
    }

    func testPretendGroupsGoAfterTheBackupAndMyResultsStay() {
        let m = model(data())
        m.prepareGroupsMigration(directory: dir)
        XCTAssertEqual(m.data.groups.map(\.name), ["Real"], "the real group waits for the answer")
        XCTAssertEqual(m.data.results.filter { $0.memberID == AppData.meID }.count, 1, "my own result stays")
        XCTAssertEqual(m.data.results.count, 1, "the pretend person's result is gone")
        XCTAssertEqual(m.data.habits.count, 1)
        XCTAssertTrue(m.needsGroupsMigrationAnswer)
        XCTAssertTrue(FileManager.default.fileExists(atPath: m.groupsBackupURL!.path))
    }

    func testASecondLaunchDoesNothing() {
        var d = data()
        d.groups.removeAll { $0.remote != nil }
        let m = model(d)
        m.prepareGroupsMigration(directory: dir)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
        let file = m.data.groupsMigration?.backupFile
        m.prepareGroupsMigration(directory: dir)
        XCTAssertEqual(m.data.groupsMigration?.backupFile, file, "no second backup")
    }

    func testAnUnwritableBackupStopsTheMigration() throws {
        let blocker = dir.appendingPathComponent("file")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: blocker)
        let m = model(data())
        m.prepareGroupsMigration(directory: blocker.appendingPathComponent("sub"))   // a file is in the way
        XCTAssertEqual(m.data.groups.count, 2, "nothing is dropped without a verified copy")
        XCTAssertNil(m.data.groupsMigration)
    }

    func testYesTakesAFreshCopyOfWhatChangedWhileTheQuestionWasOpen() async throws {
        let m = model(data())
        m.prepareGroupsMigration(directory: dir)
        let first = try XCTUnwrap(m.groupsBackupURL)
        await m.answerGroupsMigration(false)
        var newer = FriendGroup(name: "Newer", createdAt: start, createdDay: day, members: [me()])
        newer.remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner, myZone: ZoneRef(name: "m-n", owner: "me"), myShareURL: "")
        m.commit { $0.groups.append(newer) }
        await m.answerGroupsMigration(true, directory: dir)
        let second = try XCTUnwrap(m.groupsBackupURL)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path), "the older copy is kept")
        let backup = try JSONDecoder().decode(GroupsBackup.self, from: Data(contentsOf: second))
        XCTAssertEqual(backup.groups.map(\.name), ["Real", "Newer"])
    }

    func testANewGroupSinceTheLastCopyGetsOneOnTheNextLaunch() throws {
        let m = model(data())
        m.prepareGroupsMigration(directory: dir)
        let first = m.groupsBackupURL
        var newer = FriendGroup(name: "Newer", createdAt: start, createdDay: day, members: [me()])
        newer.remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner, myZone: ZoneRef(name: "m-n", owner: "me"), myShareURL: "")
        m.commit { $0.groups.append(newer) }
        m.prepareGroupsMigration(directory: dir)
        XCTAssertNotEqual(m.groupsBackupURL, first)
        XCTAssertEqual(Set(m.data.groupsMigration?.backedUp ?? []), Set(m.data.groups.map(\.id)))
    }

    // MARK: The cloud step

    func testWithoutICloudYesKeepsTheGroupPending() async {
        let m = model(data())
        m.prepareGroupsMigration(directory: dir)
        await m.answerGroupsMigration(false)
        XCTAssertEqual(m.data.groups.count, 1, "No: untouched")
        XCTAssertTrue(m.needsGroupsMigrationAnswer, "asked again next time")
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertEqual(m.data.groups.count, 1, "no backend: never dropped unseen")
        XCTAssertEqual(m.data.groupsMigration?.pendingCloud.count, 1)
        XCTAssertNotEqual(m.data.groupsMigration?.done, true)
        XCTAssertFalse(m.needsGroupsMigrationAnswer)
        XCTAssertTrue(m.groupsMigrationPending, "Settings shows the note with Retry")
    }

    func testAMemberLeavesTheGroupInICloud() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: false, others: ["pal"])
        let m = model(AppData(groups: [g]), backend: mine)
        m.prepareGroupsMigration(directory: dir)
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertTrue(m.data.groups.isEmpty)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
        XCTAssertNil(cloud.zones[g.remote!.myZone], "my zone is gone")
        XCTAssertNil(cloud.permission(of: "me", in: g.remote!.hubZone!), "I left the hub")
        XCTAssertNotNil(cloud.zones[g.remote!.hubZone!], "a member never deletes the hub")
        XCTAssertNil(cloud.permission(of: "me", in: g.remote!.acceptedZones[0]))
    }

    func testOfflineKeepsItPendingUntilItWorks() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: false, others: ["pal"])
        let m = model(AppData(groups: [g]), backend: mine)
        m.prepareGroupsMigration(directory: dir)
        mine.isOffline = true
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertEqual(m.data.groups.count, 1)
        XCTAssertTrue(m.groupsMigrationPending)
        XCTAssertNotNil(cloud.zones[g.remote!.myZone], "nothing changed in iCloud")
        mine.isOffline = false
        await m.resumeGroupsMigration()
        XCTAssertTrue(m.data.groups.isEmpty)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
    }

    func testAStepThatFailsAfterTheSyncKeepsItPending() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        // My zone belongs to someone else, so deleting it fails after the sync worked (review M5a #1).
        let g = try await cloudGroup(cloud, mine, owner: false, others: ["pal"], myZoneOwner: "pal")
        let m = model(AppData(groups: [g]), backend: mine)
        m.prepareGroupsMigration(directory: dir)
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertEqual(m.data.groups.count, 1, "stays until every step worked")
        XCTAssertEqual(m.data.groupsMigration?.pendingCloud, [g.id])
        XCTAssertNotEqual(m.data.groupsMigration?.done, true)
    }

    func testAnOwnerAloneDeletesTheHub() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: true, others: [])
        let m = model(AppData(groups: [g]), backend: mine)
        m.prepareGroupsMigration(directory: dir)
        XCTAssertEqual(m.ownedOldGroupsWithOthers, 0)
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertNil(cloud.zones[g.remote!.hubZone!])
        XCTAssertNil(cloud.zones[g.remote!.myZone])
        XCTAssertEqual(m.data.groupsMigration?.done, true)
    }

    func testAnOwnerWithOthersHandsOverAndWaitsForTheNewOwner() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: true, others: ["pal"])
        let m = model(AppData(groups: [g]), backend: mine)
        m.prepareGroupsMigration(directory: dir)
        XCTAssertEqual(m.ownedOldGroupsWithOthers, 1, "the question says it moves to the oldest member")
        await m.answerGroupsMigration(true, directory: dir)
        // Old builds hand over when the hub goes: the oldest member rebuilds it from their copy.
        XCTAssertNil(cloud.zones[g.remote!.myZone])
        XCTAssertNil(cloud.zones[g.remote!.hubZone!])
        XCTAssertEqual(m.data.groups.count, 1, "waits for the new owner")
        XCTAssertNotNil(m.data.groupsMigration?.handingOver[g.id.uuidString])
        XCTAssertTrue(m.groupsMigrationPending)
        XCTAssertNotNil(cloud.permission(of: "me", in: g.remote!.acceptedZones[0]), "still watching pal's zone")

        await m.resumeGroupsMigration()
        XCTAssertEqual(m.data.groups.count, 1, "no new hub yet")

        // Pal's phone (an old build) rebuilt the hub and announced it in pal's zone.
        let pal = cloud.backend(for: "pal")
        try await pal.save([RecordDraft(zone: g.remote!.acceptedZones[0], name: "hub", kind: LegacyGroupLeaver.announceKind, payload: Data("{}".utf8))])
        await m.resumeGroupsMigration()
        XCTAssertTrue(m.data.groups.isEmpty)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
        XCTAssertNil(cloud.permission(of: "me", in: g.remote!.acceptedZones[0]), "then I leave pal's zone")
    }

    func testAHandOverStopsWaitingAfter30Days() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: true, others: ["pal"])
        let m = model(AppData(groups: [g]), backend: mine)
        m.prepareGroupsMigration(directory: dir)
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertEqual(m.data.groups.count, 1)
        clock.advance(days: 31)
        await m.resumeGroupsMigration()
        XCTAssertTrue(m.data.groups.isEmpty)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
    }

    func testAGroupThatShowsUpAfterYesIsLeftToo() async {
        let m = model(data())
        m.prepareGroupsMigration(directory: dir)
        await m.answerGroupsMigration(true, directory: dir)
        var newer = FriendGroup(name: "Newer", createdAt: start, createdDay: day, members: [me()])
        newer.remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner, myZone: ZoneRef(name: "m-n", owner: "me"), myShareURL: "")
        m.commit { $0.groups.append(newer) }
        m.prepareGroupsMigration(directory: dir)
        XCTAssertTrue(m.data.groupsMigration?.pendingCloud.contains(newer.id) == true)
        XCTAssertTrue(m.data.groupsMigration?.backedUp.contains(newer.id) == true, "and it is in a copy first")
    }

    func testAMigrationCutShortFinishesOnTheNextLaunch() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: false, others: ["pal"])
        var d = AppData(groups: [g])
        var s = GroupMigrationState()
        s.verified = true; s.backedUp = [g.id]; s.agreed = true; s.pendingCloud = [g.id]
        d.groupsMigration = s
        let m = model(d, backend: mine)       // a new process after the app was killed
        m.prepareGroupsMigration(directory: dir)
        await m.resumeGroupsMigration()
        XCTAssertTrue(m.data.groups.isEmpty)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
    }

    func testTwoRunsAtOnceDoTheWorkOnce() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: false, others: ["pal"])
        let m = model(AppData(groups: [g]), backend: mine)
        m.prepareGroupsMigration(directory: dir)
        async let yes: Void = m.answerGroupsMigration(true, directory: dir)
        async let launch: Void = m.resumeGroupsMigration()
        _ = await (yes, launch)
        await m.resumeGroupsMigration()
        XCTAssertTrue(m.data.groups.isEmpty)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
        XCTAssertFalse(m.migrationRunning)
        XCTAssertFalse(m.sharingBusy, "the sharing gate is given back")
    }

    func testAFailedSaveChangesNothingAndLeavesNothing() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        let g = try await cloudGroup(cloud, mine, owner: false, others: ["pal"])
        let repo = SwitchableRepository()
        let m = model(AppData(groups: [g]), backend: mine, repo: repo)
        m.prepareGroupsMigration(directory: dir)
        repo.failSaves = true
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertNotEqual(m.data.groupsMigration?.agreed, true, "memory is not ahead of disk")
        XCTAssertEqual(repo.stored.groupsMigration?.agreed, false)
        XCTAssertNotNil(m.groupsMigrationError)
        XCTAssertNotNil(cloud.zones[g.remote!.myZone], "nothing left in iCloud before Yes was saved")
        XCTAssertEqual(m.data.groups.count, 1)
    }

    func testMyOwnDataIsTheSameAfterTheWholeRun() async throws {
        let cloud = InMemoryCloud(now: { self.start })
        let mine = cloud.backend(for: "me")
        var d = data()
        d.groups[1] = try await cloudGroup(cloud, mine, owner: true, others: [])
        d.saveBalance = 2
        d.savedDays = [d.habits[0].id.uuidString: [day.adding(-3)]]
        d.askedMissedDays = [d.habits[0].id.uuidString: [day.adding(-2)]]
        let m = model(d, backend: mine)
        func mineOnly(_ a: AppData) -> AppData {
            var a = a
            a.groups = []
            a.groupsMigration = nil
            a.results = a.results.filter { $0.memberID == AppData.meID }
            return a
        }
        let before = mineOnly(m.data)
        m.prepareGroupsMigration(directory: dir)
        await m.answerGroupsMigration(true, directory: dir)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
        XCTAssertEqual(mineOnly(m.data), before)
    }

    func testOldCopiesAreDeleted90DaysAfterDone() throws {
        var d = data()
        d.groups.removeAll { $0.remote != nil }
        let m = model(d)
        m.prepareGroupsMigration(directory: dir)
        let url = try XCTUnwrap(m.groupsBackupURL)
        clock.advance(days: 89)
        m.prepareGroupsMigration(directory: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        clock.advance(days: 2)
        m.prepareGroupsMigration(directory: dir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(m.groupsBackupURL)
    }

    // MARK: Reading the state

    func testAnOldFileOrADamagedStateReadsSafely() throws {
        let plain = try JSONDecoder().decode(AppData.self, from: Data(#"{"version":2,"habits":[]}"#.utf8))
        XCTAssertNil(plain.groupsMigration)
        let damaged = try JSONDecoder().decode(AppData.self, from: Data(#"{"version":2,"saveBalance":1,"groupsMigration":"junk"}"#.utf8))
        XCTAssertNil(damaged.groupsMigration, "damaged: start over (logged)")
        XCTAssertEqual(damaged.saveBalance, 1, "the rest still reads")
        let partial = try JSONDecoder().decode(AppData.self, from: Data(#"{"version":2,"groupsMigration":{"agreed":true,"pendingCloud":"x"}}"#.utf8))
        XCTAssertEqual(partial.groupsMigration?.agreed, true, "one bad field does not lose the others")
        XCTAssertEqual(partial.groupsMigration?.version, 1)
        var s = GroupMigrationState()
        s.agreed = true; s.handingOver = ["a": start]; s.doneAt = start
        XCTAssertEqual(try JSONDecoder().decode(GroupMigrationState.self, from: JSONEncoder().encode(s)), s)
    }
}
