import XCTest
import MessageUI
@testable import FunStreak

/// A brand-new person (no habits, no avatar, join push refused) can ask to join; a cancelled or failed mail does not close the report.
/// Placeholder people A (owner), N (new).
final class JoinNewUserTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))

    func testNewUserAsksToJoinEvenWhenEverySubscriptionIsRefused() async throws {
        let db = InMemoryPublicDB(now: { self.clock.date })
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        let link = JoinLink.parse(try a.sync.link(id).url)!
        db.failSubscribe = .schemaNotReady
        let n = PPhone("N", db: db, clock: clock)
        XCTAssertTrue(n.data.habits.isEmpty && n.data.sharedStreaks.isEmpty, "a brand-new person")
        let pending = try await n.sync.openInvite(link)
        try await n.sync.requestJoin(pending, habit: n.habit("Read").id)
        _ = await a.sync.reconcileAll()
        XCTAssertEqual(n.streak(id)?.pub?.joinState, .requested)
        try await a.sync.answer(id, request: "_n", yes: true)          // the owner found the request
        _ = await n.sync.reconcileAll()
        XCTAssertNotEqual(n.streak(id)?.pub?.joinState, .requested, "N is in")
    }

    func testOnlySentAndSavedCloseTheReport() {
        XCTAssertTrue(MailOutcome(.sent, error: nil).closesTheReport)
        XCTAssertTrue(MailOutcome(.saved, error: nil).closesTheReport)
        XCTAssertFalse(MailOutcome(.cancelled, error: nil).closesTheReport)
        XCTAssertFalse(MailOutcome(.failed, error: nil).closesTheReport)
        XCTAssertEqual(MailOutcome(.sent, error: NSError(domain: "x", code: 1)), .failed)
    }

    /// A failed "Ask to join" with "A new habit" leaves no habit behind, so "Try again" makes only one.
    @MainActor func testFailedJoinLeavesNoStrayHabitAndRetryMakesOne() async throws {
        let db = InMemoryPublicDB(now: { self.clock.date })
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        let link = JoinLink.parse(try a.sync.link(id).url)!
        let d = UserDefaults.standard
        let oldName = d.string(forKey: "displayName")
        defer { d.set(oldName, forKey: "displayName") }
        d.set("Mia", forKey: "displayName")
        let m = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime(),
                         backend: nil, publicStore: db.store(for: "_mia"), keyStore: InMemoryKeyStore())
        await m.openJoinLink(link)
        XCTAssertNotNil(m.pendingPublicJoin)
        db.failNext = .offline
        await m.finishPublicJoin(linking: nil)
        XCTAssertNotNil(m.joinError, "the error is shown")
        XCTAssertTrue(m.data.habits.isEmpty, "no stray habit after a failed join")
        await m.finishPublicJoin(linking: nil)
        XCTAssertNil(m.joinError)
        XCTAssertEqual(m.data.habits.count, 1, "one habit after Try again")
    }
}
