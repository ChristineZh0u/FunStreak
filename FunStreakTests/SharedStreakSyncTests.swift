import XCTest
@testable import FunStreak

/// Shared streaks M3b: invite, accept, join with a linked habit, and two phones agreeing, on the fake iCloud.
/// Placeholder people: A (creator) and B.
final class SharedStreakSyncTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private var cloud: InMemoryCloud!
    override func setUp() { cloud = InMemoryCloud(now: { self.clock.date }) }

    private final class SPhone {
        let phone: Phone
        let shared: SharedStreakSharing
        init(_ user: UserID, cloud: InMemoryCloud, clock: TestClock) {
            phone = Phone(user, cloud: cloud, clock: clock)
            shared = SharedStreakSharing(backend: phone.backend, store: phone, now: { clock.date }, timeZone: Phone.tz,
                                         displayName: { user })
        }
        var today: LocalDay { shared.today }
        func streak(_ id: UUID) -> SharedStreak? { phone.data.sharedStreaks.first { $0.id == id } }
        func habit(_ name: String, doneDaysBefore n: Int = 0) -> Habit {
            let h = Habit(name: name, emoji: "📖")
            phone.data.habits.append(h)
            for i in 1...max(n, 1) where n > 0 {
                phone.data.results.append(DayResult(memberID: AppData.meID, habitID: h.id, day: today.adding(-i), status: .done,
                                                    updatedAt: Date(), timeZoneID: Phone.tz.identifier))
            }
            return h
        }
        func checkIn(_ h: Habit) {
            phone.data.results.append(DayResult(memberID: AppData.meID, habitID: h.id, day: today, status: .done, updatedAt: Date(),
                                                timeZoneID: Phone.tz.identifier))
        }
        func status(_ id: UUID) -> SharedStreakStatus {
            var s = streak(id)!
            for i in s.members.indices where s.members[i].memberID == AppData.meID {
                s.members[i].heartbeatDays.formUnion((0...30).map { today.adding(-$0) })
            }
            return SharedStreakRules().status(s, results: ResultIndex.index(phone.data.results), now: shared.now(), today: today)
        }
    }

    private func converge(_ phones: [SPhone], rounds: Int = 6) async {
        for _ in 0..<rounds {
            for p in phones {
                do {
                    let failures = try await p.shared.reconcileAll()
                    for (id, e) in failures { XCTFail("\(p.phone.user) \(id): \(e)") }
                } catch { XCTFail("\(p.phone.user): \(error)") }
            }
        }
    }

    /// A creates "Read Together" from a habit with a 37-day streak, shares it and invites B; B links their own habit.
    private func pair() async throws -> (SPhone, SPhone, UUID, Habit, Habit) {
        let a = SPhone("A", cloud: cloud, clock: clock), b = SPhone("B", cloud: cloud, clock: clock)
        let readA = a.habit("Read", doneDaysBefore: 37)
        let readB = b.habit("Read", doneDaysBefore: 3)
        let id = UUID()
        let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: readA.id, joinDay: a.today, isCreator: true,
                                    timeZoneID: Phone.tz.identifier, heartbeatDays: [a.today])
        a.phone.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                                    startDay: a.today, firstWeekday: 2),
                                                   members: [me], createdDay: a.today)]
        try await a.shared.share(id)
        cloud.directory["b@example.com"] = "B"
        try await a.shared.invite(id, lookup: "b@example.com")
        let url = URL(string: a.streak(id)!.cloud!.hubShareURL!)!
        let pending = try await b.shared.accept(url)
        XCTAssertEqual(pending.goal.name, "Read Together")
        XCTAssertEqual(SharedStreakPeriods.defaultLink(habits: b.phone.data.habits, goal: pending.goal)?.id, readB.id,
                       "B's existing matching habit is linked by default")
        try await b.shared.join(pending, habit: readB.id)
        await converge([a, b])
        return (a, b, id, readA, readB)
    }

    func testInviteAcceptJoinAndBothPhonesAgree() async throws {
        let (a, b, id, readA, readB) = try await pair()
        XCTAssertEqual(b.streak(id)?.cloud?.joinState, .joined)
        XCTAssertEqual(a.streak(id)?.members.count, 2)
        XCTAssertEqual(b.streak(id)?.members.count, 2)
        XCTAssertEqual(a.streak(id)?.members.first { $0.userID == "B" }?.habitID, readB.id, "A counts B's own linked habit")
        // B joined today, so B counts from tomorrow. Tomorrow both read.
        clock.advance(days: 1)
        a.checkIn(readA); b.checkIn(readB)
        await converge([a, b])
        clock.advance(days: 2)
        await converge([a, b])
        XCTAssertEqual(a.status(id).current, 1)
        XCTAssertEqual(b.status(id).current, 1, "the same result on both phones")
        // A's personal streak is A's: 37 before, then today and tomorrow's check-in make it longer; shared code wrote nothing.
        let aDays = Set(a.phone.data.results.filter { $0.memberID == AppData.meID && $0.habitID == readA.id && $0.isSuccess }.map(\.day))
        XCTAssertEqual(aDays.count, 38)
    }

    func testAForwardedLinkIsRefused() async throws {
        let (a, _, id, _, _) = try await pair()
        let c = SPhone("C", cloud: cloud, clock: clock)
        do { _ = try await c.shared.accept(URL(string: a.streak(id)!.cloud!.hubShareURL!)!); XCTFail() }
        catch let e as BackendError { XCTAssertEqual(e, .notInvited) }
        XCTAssertTrue(c.phone.data.sharedStreaks.isEmpty)
    }

    func testOnlyTheOwnerInvitesAndNewInvitesStopAtEight() async throws {
        let (a, b, id, _, _) = try await pair()
        cloud.directory["c@example.com"] = "C"
        do { try await b.shared.invite(id, lookup: "c@example.com"); XCTFail() } catch let e as SharingError { XCTAssertEqual(e, .notOwner) }
        for i in 0..<6 { cloud.directory["p\(i)@example.com"] = "P\(i)"; try await a.shared.invite(id, lookup: "p\(i)@example.com") }
        await converge([a])
        cloud.directory["late@example.com"] = "Late"
        do { try await a.shared.invite(id, lookup: "late@example.com"); XCTFail("a 9th person was invited") }
        catch let e as SharingError { XCTAssertEqual(e, .groupFull) }
    }

    func testTheJoinDayIsTheJoinersEvenWhenTheOwnerIsLate() async throws {
        let a = SPhone("A", cloud: cloud, clock: clock), b = SPhone("B", cloud: cloud, clock: clock)
        let readA = a.habit("Read"), readB = b.habit("Read")
        let id = UUID()
        a.phone.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                                    startDay: a.today, firstWeekday: 2),
                                                   members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: readA.id,
                                                                                joinDay: a.today, isCreator: true, timeZoneID: Phone.tz.identifier)],
                                                   createdDay: a.today)]
        try await a.shared.share(id)
        cloud.directory["b@example.com"] = "B"
        try await a.shared.invite(id, lookup: "b@example.com")
        let joinDay = b.today
        try await b.shared.join(try await b.shared.accept(URL(string: a.streak(id)!.cloud!.hubShareURL!)!), habit: readB.id)
        await converge([a], rounds: 1)                        // the owner opens the inbox
        await converge([b], rounds: 1)                        // B leaves the hello
        clock.advance(days: 1)
        await converge([a, b])                                // the owner reads it a day later
        let entry = a.streak(id)?.cloud?.roster.first { $0.userID == "B" }
        XCTAssertEqual(entry?.state, .approved)
        XCTAssertEqual(entry?.joinDay, joinDay, "B's own join day, not the day the owner caught up")
        XCTAssertEqual(a.streak(id)?.members.first { $0.userID == "B" }?.joinDay, joinDay)
    }

    func testTheOwnersPeriodsReachTheMember() async throws {
        let (a, b, id, readA, readB) = try await pair()
        for _ in 0..<2 {
            clock.advance(days: 1)
            a.checkIn(readA); b.checkIn(readB)
            await converge([a, b])
        }
        clock.advance(days: 2)
        // The owner writes its judged periods into the hub; the member keeps them as the authority.
        a.phone.update { d in
            let i = d.sharedStreaks.firstIndex { $0.id == id }!
            d.sharedStreaks[i].ledger = SharedStreakRules().extendLedger(d.sharedStreaks[i], results: ResultIndex.index(d.results),
                                                                          now: self.clock.date, today: a.today)
        }
        await converge([a, b])
        XCTAssertEqual(b.streak(id)?.ownerLedger, a.streak(id)?.ledger)
        XCTAssertFalse(b.streak(id)?.ownerLedger?.isEmpty ?? true)
    }

    func testARemovedMemberIsMarkedRemoved() async throws {
        let (a, _, id, _, _) = try await pair()
        try await a.phone.backend.removeParticipant("B", from: a.streak(id)!.cloud!.hubZone)
        await converge([a])
        XCTAssertEqual(a.streak(id)?.cloud?.roster.first { $0.userID == "B" }?.state, .removed)
        XCTAssertNotNil(a.streak(id)?.members.first { $0.userID == "B" }?.leftDay)
    }
}
