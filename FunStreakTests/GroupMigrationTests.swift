import XCTest
@testable import FunStreak

/// M5a: people-groups move out. A verified backup first, one Yes/No for real groups, a resumable cloud step.
@MainActor
final class GroupMigrationTests: XCTestCase {
    private var dir: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("migration-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func model(_ data: AppData) -> AppModel {
        let repo = InMemoryRepository()
        try? repo.save(data)
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return AppModel(repository: repo, calculator: StreakCalculator(calendar: c), nightStore: InMemoryNightStore(),
                        screenTime: NoScreenTime(), now: { self.now }, backend: nil)
    }

    private func data() -> AppData {
        let read = Habit(name: "Read", emoji: "📖")
        let day = LocalDay(now, in: TimeZone(identifier: "America/Los_Angeles")!)
        let pal = Membership(memberID: UUID(), name: "Pal", joinedAt: now, joinDay: day, isDemo: true, timeZoneID: "UTC")
        let me = Membership(memberID: AppData.meID, name: "Me", joinedAt: now, joinDay: day, timeZoneID: "UTC")
        let local = FriendGroup(name: "Pretend", createdAt: now, createdDay: day, members: [me, pal],
                                links: [GroupLink(memberID: AppData.meID, habitID: read.id, isSleep: false, linkedDay: day)], isDemo: true)
        var cloudGroup = FriendGroup(name: "Real", createdAt: now, createdDay: day, members: [me])
        cloudGroup.remote = RemoteGroup(myUserID: "me", ownerUserID: "me", role: .owner, myZone: ZoneRef(name: "m-x", owner: "me"), myShareURL: "")
        let results = [DayResult(memberID: AppData.meID, habitID: read.id, day: day, status: .done, updatedAt: now, timeZoneID: "UTC"),
                       DayResult(memberID: pal.memberID, habitID: read.id, day: day, status: .done, updatedAt: now, timeZoneID: "UTC")]
        return AppData(habits: [read], groups: [local, cloudGroup], results: results)
    }

    func testTheBackupHoldsEveryGroupAndDecodesBack() throws {
        let url = try GroupMigration.writeBackup(data(), to: dir, now: now)
        let backup = try JSONDecoder().decode(GroupsBackup.self, from: Data(contentsOf: url))
        XCTAssertEqual(backup.groups.map(\.name), ["Pretend", "Real"])
        XCTAssertEqual(backup.otherResults.count, 1, "the pretend person's result is in the copy")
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

    func testNoLeavesTheCloudGroupAndYesRemovesIt() async {
        let m = model(data())
        m.prepareGroupsMigration(directory: dir)
        await m.answerGroupsMigration(false)
        XCTAssertEqual(m.data.groups.count, 1, "No: untouched")
        XCTAssertTrue(m.needsGroupsMigrationAnswer, "asked again next time")
        await m.answerGroupsMigration(true)
        XCTAssertTrue(m.data.groups.isEmpty)
        XCTAssertEqual(m.data.groupsMigration?.done, true)
        XCTAssertFalse(m.needsGroupsMigrationAnswer)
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
}
