import XCTest
@testable import FunStreak

/// Shared streaks M3a: what a phone accepts from cloud records written by others.
final class SharedStreakRecordsTests: XCTestCase {
    private let id = UUID()
    private var hub: ZoneRef { ZoneRef(name: SharedZones.hub(id), owner: "owner") }
    private func d(_ day: Int, _ month: Int = 12) -> LocalDay { LocalDay(year: 2026, month: month, day: day) }

    private func record(_ kind: String, _ payload: Data, zone: ZoneRef? = nil, by: UserID = "owner", creator: UserID? = nil) -> BackendRecord {
        BackendRecord(zone: zone ?? hub, name: "x", kind: kind, payload: payload, creator: creator ?? by, lastModifiedBy: by, modifiedAt: Date())
    }

    private func goalPayload(_ change: (inout SharedGoalPayload) -> Void = { _ in }) -> Data {
        var p = SharedGoalPayload(schemaVersion: 2, streakID: id.uuidString, name: "Gym Together", emoji: "🏋️",
                                  schedule: .timesPerPeriod(.week, 3), rule: "allActive", startDay: d(7), firstWeekday: 2,
                                  targetChanges: [], createdDay: d(2), ownerUserID: "owner", endedDay: nil)
        change(&p)
        return SharedCodec.encode(p)
    }

    func testTheOwnersGoalIsRead() throws {
        let g = try XCTUnwrap(SharedRecordRules.goal(record(SharedKind.goal, goalPayload()), hub: hub))
        XCTAssertEqual(g.streakID, id)
        XCTAssertEqual(g.goal.schedule, .timesPerPeriod(.week, 3))
        XCTAssertEqual(g.goal.startDay, d(7))
        XCTAssertFalse(g.unsupported)
    }

    func testAGoalWrittenOrChangedByAnyoneElseIsIgnored() {
        XCTAssertNil(SharedRecordRules.goal(record(SharedKind.goal, goalPayload(), by: "mallory"), hub: hub))
        XCTAssertNil(SharedRecordRules.goal(record(SharedKind.goal, goalPayload(), by: "mallory", creator: "owner"), hub: hub),
                     "changed by someone else")
        XCTAssertNil(SharedRecordRules.goal(record(SharedKind.goal, goalPayload { $0.streakID = UUID().uuidString }), hub: hub),
                     "a goal for another streak")
        XCTAssertNil(SharedRecordRules.goal(record(SharedKind.goal, goalPayload { $0.ownerUserID = "mallory" }), hub: hub))
        XCTAssertNil(SharedRecordRules.goal(record(SharedKind.goal, goalPayload { $0.startDay = d(1).adding(900) }), hub: hub),
                     "an absurd start day")
    }

    func testGoalValuesAreClamped() throws {
        let g = try XCTUnwrap(SharedRecordRules.goal(record(SharedKind.goal, goalPayload {
            $0.name = String(repeating: "x", count: 500) + "\u{202E}"
            $0.emoji = "not an emoji"
            $0.schedule = .timesPerPeriod(.week, 99)
            $0.firstWeekday = 12
            $0.targetChanges = [.init(from: d(21), target: 500), .init(from: d(14), target: -3)]
        }), hub: hub))
        XCTAssertEqual(g.goal.name.count, 40)
        XCTAssertEqual(g.goal.emoji, "🔥")
        XCTAssertEqual(g.goal.schedule, .timesPerPeriod(.week, 6))
        XCTAssertEqual(g.goal.firstWeekday, 7)
        XCTAssertEqual(g.goal.targetChanges.map(\.target), [1, 6], "sorted and clamped")
        let empty = try XCTUnwrap(SharedRecordRules.goal(record(SharedKind.goal, goalPayload { $0.schedule = .weekdays([]) }), hub: hub))
        XCTAssertEqual(empty.goal.schedule, .daily)
    }

    func testANewerRuleOrSchemaIsUnsupported() throws {
        XCTAssertTrue(try XCTUnwrap(SharedRecordRules.goal(record(SharedKind.goal, goalPayload { $0.rule = "groupTotal" }), hub: hub)).unsupported)
        XCTAssertTrue(try XCTUnwrap(SharedRecordRules.goal(record(SharedKind.goal, goalPayload { $0.schemaVersion = 3 }), hub: hub)).unsupported)
    }

    func testOwnerRunsAreReadAndForgedOrUnknownOnesAreNot() throws {
        let good = SharedCodec.encode(PeriodRunsPayload(streakID: id.uuidString, runs: [
            .init(first: d(7), last: d(14), count: 2, outcome: "succeeded"), .init(first: d(21), last: d(21), count: 1, outcome: "broken")]))
        let runs = try XCTUnwrap(SharedRecordRules.runs(record(SharedKind.periods, good), hub: hub, streakID: id))
        XCTAssertEqual(runs.map(\.outcome), [.succeeded, .broken])
        let zero = SharedCodec.encode(PeriodRunsPayload(streakID: id.uuidString, runs: [.init(first: d(7), last: d(7), count: 0, outcome: "broken")]))
        XCTAssertNil(SharedRecordRules.runs(record(SharedKind.periods, zero), hub: hub, streakID: id), "a run of 0 is never written: rejected")
        let old = SharedCodec.encode(SharedGoalPayload(schemaVersion: 1, streakID: id.uuidString, name: "x", emoji: "🔥", schedule: .daily,
                                                       rule: "allActive", startDay: d(7), firstWeekday: 2, targetChanges: [], createdDay: d(2),
                                                       ownerUserID: "owner", endedDay: nil))
        XCTAssertNil(SharedRecordRules.goal(record(SharedKind.goal, old), hub: hub), "an older schema is rejected")
        XCTAssertNil(SharedRecordRules.runs(record(SharedKind.periods, good, by: "mallory"), hub: hub, streakID: id))
        XCTAssertNil(SharedRecordRules.runs(record(SharedKind.periods, good), hub: hub, streakID: UUID()))
        let unknown = SharedCodec.encode(PeriodRunsPayload(streakID: id.uuidString, runs: [.init(first: d(7), last: d(7), count: 1, outcome: "glorious")]))
        XCTAssertNil(SharedRecordRules.runs(record(SharedKind.periods, unknown), hub: hub, streakID: id))
        let overlapping = SharedCodec.encode(PeriodRunsPayload(streakID: id.uuidString, runs: [
            .init(first: d(7), last: d(14), count: 2, outcome: "succeeded"), .init(first: d(14), last: d(21), count: 2, outcome: "broken")]))
        XCTAssertNil(SharedRecordRules.runs(record(SharedKind.periods, overlapping), hub: hub, streakID: id))
    }

    func testAMembersLinkMustBeTheirsWithAPlausibleJoinDay() throws {
        let zone = ZoneRef(name: SharedZones.member(id, user: "sam"), owner: "sam")
        let link = StreakLinkPayload(streakID: id.uuidString, habitID: UUID(), name: "Sam", joinDay: d(3), timeZoneID: "Nowhere/Else")
        let ok = try XCTUnwrap(SharedRecordRules.link(record(SharedKind.link, SharedCodec.encode(link), zone: zone, by: "sam"),
                                                      memberZone: zone, streakID: id, createdDay: d(2), today: d(4)))
        XCTAssertEqual(ok.timeZoneID, "UTC", "an unknown zone falls back")
        XCTAssertNil(SharedRecordRules.link(record(SharedKind.link, SharedCodec.encode(link), zone: zone, by: "mallory", creator: "sam"),
                                            memberZone: zone, streakID: id, createdDay: d(2), today: d(4)))
        var future = link; future.joinDay = d(20)
        XCTAssertNil(SharedRecordRules.link(record(SharedKind.link, SharedCodec.encode(future), zone: zone, by: "sam"),
                                            memberZone: zone, streakID: id, createdDay: d(2), today: d(4)))
        let otherZone = ZoneRef(name: SharedZones.member(id, user: "kai"), owner: "sam")
        XCTAssertNil(SharedRecordRules.link(record(SharedKind.link, SharedCodec.encode(link), zone: otherZone, by: "sam"),
                                            memberZone: otherZone, streakID: id, createdDay: d(2), today: d(4)), "not their zone name")
    }

    func testAGroupsBuildRefusesASharedStreakInvite() async throws {
        // The people-group code (and older builds) only accept "hub-" zones, so a shared streak link is never misread.
        let cloud = InMemoryCloud()
        let owner = cloud.backend(for: "owner")
        let zone = try await owner.ensureZone(SharedZones.hub(id))
        let url = try await owner.createShare(zone: zone, publicPermission: .none, title: "Gym Together")
        try await owner.addParticipant("sam", to: zone, permission: .readOnly)
        let phone = Phone("sam", cloud: cloud, clock: TestClock(Date()))
        do { _ = try await phone.sharing.acceptInvite(url); XCTFail() } catch let e as SharingError { XCTAssertEqual(e, .notAGroupInvite) }
        XCTAssertTrue(phone.data.groups.isEmpty)
    }
}
