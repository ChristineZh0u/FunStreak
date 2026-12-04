import XCTest
@testable import FunStreak

/// Plan B P7: old CKShare shared streaks become local-only, and their iCloud zones and accepted shares go.
final class LegacySharingCleanupTests: XCTestCase {
    let today = LocalDay(Date(timeIntervalSince1970: 1_800_000_000), in: TimeZone(identifier: "UTC")!)

    private func oldStreak(partner: SharedStreakMember, myHabit: UUID) -> SharedStreak {
        let me = SharedStreakMember(memberID: AppData.meID, userID: "_me", name: "Me", habitID: myHabit, joinDay: today.adding(-5),
                                    isCreator: false, timeZoneID: "UTC")
        let zone = ZoneRef(name: "ss-hub-x", owner: "_sam")
        var s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                startDay: today.adding(-5), firstWeekday: 2),
                             members: [me, partner], createdDay: today.adding(-5),
                             cloud: SharedCloud(myUserID: "_me", ownerUserID: "_sam", hubZone: zone, hubShareURL: nil,
                                                myZone: ZoneRef(name: "ss-m-x", owner: "_me"), myShareURL: "x"))
        s.ledger = [SharedPeriodRun(first: today.adding(-3), last: today.adding(-1), count: 3, outcome: .succeeded)]
        s.creatorUserID = "_sam"
        return s
    }

    func testAnOldStreakBecomesLocalOnlyAndKeepsMyHabit() {
        let read = Habit(name: "Read", emoji: "📖")
        let partner = SharedStreakMember(memberID: UUID(), userID: "_sam", name: "Sam", habitID: UUID(), joinDay: today.adding(-5),
                                         isCreator: true, timeZoneID: "UTC")
        var d = AppData(habits: [read], groups: [], results: [
            DayResult(memberID: AppData.meID, habitID: read.id, day: today.adding(-1), status: .done, updatedAt: Date(), timeZoneID: "UTC"),
            DayResult(memberID: partner.memberID, habitID: partner.habitID, day: today.adding(-1), status: .done, updatedAt: Date(), timeZoneID: "UTC"),
        ])
        let fresh = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Walk", emoji: "🚶", schedule: .daily, startDay: today, firstWeekday: 2),
                                 members: [], createdDay: today)
        d.sharedStreaks = [oldStreak(partner: partner, myHabit: read.id), fresh]

        XCTAssertTrue(LegacySharingCleanup.convert(&d))
        let s = d.sharedStreaks[0]
        XCTAssertNil(s.cloud)
        XCTAssertNil(s.creatorUserID)
        XCTAssertEqual(s.legacyFresh, true)
        XCTAssertTrue(s.ledger.isEmpty, "together history starts fresh")
        XCTAssertEqual(s.members.map(\.memberID), [AppData.meID])
        XCTAssertEqual(s.members.first?.isCreator, true, "I can invite people again")
        XCTAssertEqual(d.results.map(\.memberID), [AppData.meID], "my days stay, Sam's go")
        XCTAssertEqual(d.habits.map(\.id), [read.id])
        XCTAssertNil(d.sharedStreaks[1].legacyFresh, "a local or new streak is not touched")
        XCTAssertFalse(LegacySharingCleanup.convert(&d), "running again changes nothing")
    }

    func testTheCloudStepDeletesMyOldZonesAndLeavesSharesButKeepsGroupZones() async throws {
        let cloud = InMemoryCloud()
        let me = cloud.backend(for: "_me"), sam = cloud.backend(for: "_sam")
        let mine = try await me.ensureZone("ss-hub-abc")
        let group = try await me.ensureZone("g-family")
        let samZone = try await sam.ensureZone("ss-m-abc-sam")
        let url = try await sam.createShare(zone: samZone, publicPermission: .readOnly, title: "x")
        _ = try await me.acceptShare(url)
        let samGroup = try await sam.ensureZone("g-sam")
        _ = try await me.acceptShare(try await sam.createShare(zone: samGroup, publicPermission: .readOnly, title: "y"))

        try await LegacySharingCleanup.cleanCloud(me)

        let owned = try await me.ownedZones()
        XCTAssertFalse(owned.contains(mine))
        XCTAssertTrue(owned.contains(group), "old people-group zones are the migration's")
        let visible = await me.visibleZones()
        XCTAssertFalse(visible.contains(samZone), "the old shared-streak share is left")
        XCTAssertTrue(visible.contains(samGroup))
        try await LegacySharingCleanup.cleanCloud(me)        // a second run is fine
    }

    func testTheAppRunsThePhoneStepOnceEvenWithoutICloud() async {
        let model = AppModel(repository: InMemoryRepository(), backend: nil)
        let partner = SharedStreakMember(memberID: UUID(), userID: "_sam", name: "Sam", habitID: UUID(), joinDay: today, timeZoneID: "UTC")
        let read = Habit(name: "Read", emoji: "📖")
        model.update { d in d.habits = [read]; d.sharedStreaks = [self.oldStreak(partner: partner, myHabit: read.id)] }
        await model.cleanUpLegacySharing()
        XCTAssertEqual(model.data.legacySharingCleanup, 1, "the iCloud step waits for a sign-in")
        XCTAssertNil(model.data.sharedStreaks.first?.cloud)
    }
}
