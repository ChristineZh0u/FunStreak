import XCTest
@testable import FunStreak

/// Shared streaks M4: leaving, removing, ending and owner hand-off on the fake iCloud. Placeholder people A, B, C.
extension SharedStreakSyncTests {
    /// A, B and C in "Read Together".
    private func trio() async throws -> (SPhone, SPhone, SPhone, UUID, [Habit]) {
        let (a, b, id, readA, readB) = try await pair()
        let c = SPhone("C", cloud: cloud, clock: clock)
        let readC = c.habit("Read")
        clock.advance(days: 1)                               // C joins a day after B, so B is older
        cloud.directory["c@example.com"] = "C"
        try await a.shared.invite(id, lookup: "c@example.com")
        try await c.shared.join(try await c.shared.accept(URL(string: a.streak(id)!.cloud!.hubShareURL!)!), habit: readC.id)
        await converge([a, b, c], rounds: 8)
        XCTAssertEqual(a.streak(id)?.members.count, 3)
        return (a, b, c, id, [readA, readB, readC])
    }

    func testALeaverKeepsTheirHabitAndTheOthersCarryOn() async throws {
        let (a, b, c, id, habits) = try await trio()
        for _ in 0..<2 {
            clock.advance(days: 1)
            a.checkIn(habits[0]); b.checkIn(habits[1]); c.checkIn(habits[2])
            await converge([a, b, c])
        }
        let cResults = c.phone.data.results.filter { $0.habitID == habits[2].id }.count
        try await c.shared.leave(id)
        XCTAssertNil(c.streak(id), "gone from the leaver's phone")
        XCTAssertNotNil(c.phone.data.habits.first { $0.id == habits[2].id }, "the leaver's habit stays")
        XCTAssertEqual(c.phone.data.results.filter { $0.habitID == habits[2].id }.count, cResults, "and its history")
        await converge([a, b], rounds: 2)
        XCTAssertEqual(a.streak(id)?.cloud?.roster.first { $0.userID == "C" }?.state, .approved, "not right away")
        clock.date += 2 * 3600
        await converge([a, b], rounds: 2)
        XCTAssertEqual(a.streak(id)?.cloud?.roster.first { $0.userID == "C" }?.state, .left, "still gone an hour later")
        XCTAssertNotNil(a.streak(id)?.members.first { $0.userID == "C" }?.leftDay)
        // A and B carry on.
        clock.advance(days: 1)
        a.checkIn(habits[0]); b.checkIn(habits[1])
        await converge([a, b])
        clock.advance(days: 2)
        await converge([a, b])
        XCTAssertGreaterThanOrEqual(a.status(id).current, 1)
        XCTAssertNotEqual(a.status(id).state, .waiting(needed: 1))
    }

    func testDownToOneItWaitsAndKeepsTheNumber() async throws {
        let (a, b, id, readA, readB) = try await pair()
        clock.advance(days: 1)
        a.checkIn(readA); b.checkIn(readB)
        await converge([a, b])
        clock.advance(days: 2)
        await converge([a, b])
        let before = a.status(id).current
        XCTAssertEqual(before, 1)
        try await b.shared.leave(id)
        await converge([a], rounds: 2)
        clock.date += 2 * 3600
        await converge([a], rounds: 2)
        let st = a.status(id)
        XCTAssertEqual(st.state, .waiting(needed: 1))
        XCTAssertEqual(st.current, before)
    }

    func testTheOwnerLeavingHandsOverWithTheSameGoal() async throws {
        let (a, b, c, id, _) = try await trio()
        try await a.shared.leave(id)
        await converge([b, c], rounds: 2)
        clock.date += 2 * 3600
        await converge([b, c], rounds: 8)
        XCTAssertEqual(b.streak(id)?.cloud?.isOwner, true, "B (oldest) takes over")
        XCTAssertEqual(c.streak(id)?.cloud?.ownerUserID, "B")
        XCTAssertEqual(c.streak(id)?.goal.name, "Read Together")
        XCTAssertEqual(b.streak(id)?.cloud?.roster.first { $0.userID == "A" }?.state, .left)
        // The new owner can invite.
        cloud.directory["d@example.com"] = "D"
        try await b.shared.invite(id, lookup: "d@example.com")
    }

    func testOnlyTheOwnerRemovesAndTheRemovedPersonLosesAccess() async throws {
        let (a, b, c, id, _) = try await trio()
        do { try await b.shared.remove(id, user: "C"); XCTFail() } catch let e as SharingError { XCTAssertEqual(e, .notOwner) }
        try await a.shared.remove(id, user: "C")
        await converge([a, b, c], rounds: 6)
        XCTAssertEqual(a.streak(id)?.cloud?.roster.first { $0.userID == "C" }?.state, .removed)
        for p in [a, b] {
            let who = try await p.phone.backend.participants(of: p.streak(id)!.cloud!.myZone).map(\.userID)
            XCTAssertFalse(who.contains("C"), "\(p.phone.user) still shares with C")
        }
    }

    func testEndingKeepsAReadOnlyCopyOnEveryPhone() async throws {
        let (a, b, id, readA, readB) = try await pair()
        clock.advance(days: 1)
        a.checkIn(readA); b.checkIn(readB)
        await converge([a, b])
        try await a.shared.end(id)
        await converge([b], rounds: 2)
        XCTAssertNotNil(a.streak(id)?.endedDay)
        XCTAssertNotNil(b.streak(id)?.endedDay)
        XCTAssertNil(b.streak(id)?.cloud, "B left iCloud")
        XCTAssertEqual(b.status(id).state, .ended)
        await b.shared.forget(id)
        XCTAssertNil(b.streak(id))
        XCTAssertNotNil(b.phone.data.habits.first { $0.id == readB.id }, "B's habit stays")
    }
}
