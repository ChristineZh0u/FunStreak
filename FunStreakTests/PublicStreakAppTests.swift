import XCTest
@testable import FunStreak

/// Plan B P5: the app glue. Two AppModels on one fake public DB: invite message, paste, ask to join, Yes, both agree.
@MainActor
final class PublicStreakAppTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var db: InMemoryPublicDB!
    private var savedName: String?
    /// Inviting and joining need a display name. It lives in UserDefaults, which the simulator shares with UI-test runs (the
    /// debug join demo clears it), so each test sets its own and puts the old one back.
    override func setUp() {
        db = InMemoryPublicDB(now: { self.now })
        savedName = UserDefaults.standard.string(forKey: "displayName")
        UserDefaults.standard.set("Sam", forKey: "displayName")
    }
    override func tearDown() { UserDefaults.standard.set(savedName, forKey: "displayName") }

    private func model(_ user: UserID?, habits: [Habit] = []) -> AppModel {
        let repo = InMemoryRepository()
        try? repo.save(AppData(habits: habits, groups: [], results: []))
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return AppModel(repository: repo, calculator: StreakCalculator(calendar: c), nightStore: InMemoryNightStore(),
                        screenTime: NoScreenTime(), now: { self.now }, backend: nil,
                        publicStore: db.store(for: user), keyStore: InMemoryKeyStore())
    }

    func testTheInviteMessageCarriesAPasteableLink() {
        let link = JoinLink(secret: .random(), ownerSigningKey: StreakIdentity.random().signingPublic, ownerUserID: "_a")
        let text = AppModel.inviteMessage(name: "读书", link: link)
        XCTAssertTrue(text.contains(link.url.absoluteString))
        XCTAssertTrue(text.contains("读书"))
        XCTAssertEqual(JoinLink.parse(text: text), link, "pasting the whole message works")
        XCTAssertTrue(text.contains(AppModel.appPageURL), "a friend without the app gets the app page")
        XCTAssertEqual(text.components(separatedBy: "https://").count, 2, "the app page is the only https link; the join link is funstreak://")
    }

    func testInviteAskYesAndBothPhonesAgree() async throws {
        let readA = Habit(name: "Read", emoji: "📖"), readB = Habit(name: "Read", emoji: "📖")
        let a = model("_a", habits: [readA]), b = model("_b", habits: [readB])
        let s = try XCTUnwrap(a.createSharedStreak(habit: readA.id, startDay: a.todayKey))
        guard case .link(let link) = await a.startInvite(sharedStreak: s.id) else { return XCTFail("no link") }
        XCTAssertEqual(link.ownerUserID, "_a")

        let opened = await b.openPastedInvite("Join my shared streak \"Read\"… \(link.url.absoluteString) Don't have the app yet?")
        XCTAssertTrue(opened)
        XCTAssertNil(b.joinError)
        XCTAssertEqual(b.pendingPublicJoin?.goal.name, "Read")
        await b.finishPublicJoin(linking: readB.id)
        XCTAssertNil(b.pendingPublicJoin)
        XCTAssertEqual(b.sharedStreak(s.id)?.pub?.joinState, .requested)
        XCTAssertNotNil(b.publicStateNote(b.sharedStreak(s.id)!), "Waiting for A to let you in")

        await a.syncGroups(force: true)
        XCTAssertEqual(a.sharedStreak(s.id)?.pub?.requests.map(\.userID), ["_b"])
        await a.answerJoinRequest(s.id, user: "_b", yes: true)
        await b.syncGroups(force: true)
        await a.syncGroups(force: true)
        XCTAssertEqual(b.sharedStreak(s.id)?.pub?.joinState, .joined)
        XCTAssertEqual(a.sharedStreak(s.id)?.members.count, 2)
        XCTAssertEqual(b.sharedStreak(s.id)?.members.count, 2)
        XCTAssertEqual(a.sharedActions(a.sharedStreak(s.id)!), [.leave, .end], "owner with others: Leave and End")
    }

    func testOnlyTheOwnerRenamesAndMembersGetTheNewName() async throws {
        UserDefaults.standard.set("Sam", forKey: "displayName")
        let readA = Habit(name: "Read", emoji: "📖"), readB = Habit(name: "Read", emoji: "📖")
        let a = model("_a", habits: [readA]), b = model("_b", habits: [readB])
        let s = try XCTUnwrap(a.createSharedStreak(habit: readA.id, startDay: a.todayKey))
        guard case .link(let link) = await a.startInvite(sharedStreak: s.id) else { return XCTFail() }
        await b.openJoinLink(link)
        await b.finishPublicJoin(linking: readB.id)
        await a.syncGroups(force: true)
        await a.answerJoinRequest(s.id, user: "_b", yes: true)
        await b.syncGroups(force: true)
        XCTAssertEqual(b.sharedStreak(s.id)?.pub?.joinState, .joined)

        XCTAssertEqual(b.renameSharedStreak(s.id, to: "Hijack"), .notOwner, "a member cannot rename")
        XCTAssertFalse(b.canRenameSharedStreak(b.sharedStreak(s.id)!))
        XCTAssertEqual(a.renameSharedStreak(s.id, to: "   "), .empty)
        XCTAssertEqual(a.renameSharedStreak(s.id, to: "操你妈"), .filtered, "the word filter applies")
        XCTAssertEqual(a.sharedStreak(s.id)?.goal.name, "Read", "refused names change nothing")

        XCTAssertEqual(a.renameSharedStreak(s.id, to: String(repeating: "x", count: 60)), .ok)
        XCTAssertEqual(a.sharedStreak(s.id)?.goal.name.count, 40, "at most 40 characters")
        XCTAssertEqual(a.renameSharedStreak(s.id, to: "Evening Reading"), .ok)
        XCTAssertEqual(a.habit(readA.id)?.name, "Read", "the owner's own habit keeps its name")
        await a.syncGroups(force: true)                              // the owner's hub is written with the new name
        await b.syncGroups(force: true)                              // the member reads it
        XCTAssertEqual(b.sharedStreak(s.id)?.goal.name, "Evening Reading")
        XCTAssertEqual(b.habit(readB.id)?.name, "Read", "a member's habit is untouched")
    }

    func testPastingTextWithoutALinkSaysSo() async {
        let b = model("_b")
        let opened = await b.openPastedInvite("hello there")
        XCTAssertFalse(opened)
        XCTAssertEqual(b.joinError, SharingTexts.noInviteLinkInText)
    }

    func testJoiningSignedOutSaysSignIn() async {
        let b = model(nil)
        let link = JoinLink(secret: .random(), ownerSigningKey: StreakIdentity.random().signingPublic, ownerUserID: "_a")
        await b.openJoinLink(link)
        XCTAssertEqual(b.joinError, SharingTexts.joinNeedsICloud)
        XCTAssertNil(b.pendingPublicJoin)
    }

    func testALeaverIsHiddenFromToday() async throws {
        let readA = Habit(name: "Read", emoji: "📖"), readB = Habit(name: "Read", emoji: "📖")
        let a = model("_a", habits: [readA]), b = model("_b", habits: [readB])
        let s = try XCTUnwrap(a.createSharedStreak(habit: readA.id, startDay: a.todayKey))
        guard case .link(let link) = await a.startInvite(sharedStreak: s.id) else { return XCTFail() }
        await b.openJoinLink(link)
        await b.finishPublicJoin(linking: readB.id)
        await a.syncGroups(force: true)
        await a.answerJoinRequest(s.id, user: "_b", yes: true)
        await b.syncGroups(force: true)
        await b.leaveSharedStreak(s.id)
        XCTAssertFalse(b.todaySharedStreaks.contains { $0.id == s.id }, "out of sight while the leave finishes")
    }

    // MARK: Speed (docs: performance bug, build 159)

    /// Two friends in one group (A owner, B member), both synced.
    private func pair() async throws -> (AppModel, AppModel, SharedStreak, Habit) {
        let readA = Habit(name: "Read", emoji: "📖"), readB = Habit(name: "Read", emoji: "📖")
        let a = model("_a", habits: [readA]), b = model("_b", habits: [readB])
        let s = try XCTUnwrap(a.createSharedStreak(habit: readA.id, startDay: a.todayKey))
        guard case .link(let link) = await a.startInvite(sharedStreak: s.id) else { throw XCTSkip("no link") }
        await b.openJoinLink(link)
        await b.finishPublicJoin(linking: readB.id)
        await a.syncGroups(force: true)
        await a.answerJoinRequest(s.id, user: "_b", yes: true)
        for _ in 0..<2 { await b.syncGroups(force: true); await a.syncGroups(force: true) }
        return (a, b, s, readB)
    }

    /// B checks in; one sync on B sends it. A gets the push for that group: its Feed shows B's check-in at once (in place,
    /// no pull to refresh), and the push names the right group.
    func testAFriendsCheckInIsInMyFeedAfterOnePush() async throws {
        let (a, b, s, readB) = try await pair()
        b.toggleToday(habit: readB.id)
        XCTAssertNotNil(b.checkInSendingSince, "shown as Sending")
        now = now.addingTimeInterval(5)
        await b.syncGroups(force: true)
        XCTAssertNil(b.checkInSendingSince, "and then Sent")
        let pub = try XCTUnwrap(a.sharedStreak(s.id)?.pub)
        let tag = try XCTUnwrap(a.publicSync?.streakKey(s.id, generation: pub.generation).tag)
        XCTAssertEqual(a.publicSync?.streakIDs(forSubscription: "ss-" + tag), [s.id], "the push is about this group")
        XCTAssertFalse(a.feedItems.contains { $0.kind == .checkin && $0.userID == "_b" && $0.day == a.todayKey })
        await a.refreshForPush(subscription: "ss-" + tag)
        XCTAssertTrue(a.feedItems.contains { $0.kind == .checkin && $0.userID == "_b" && $0.day == a.todayKey },
                      "B's check-in is in A's Feed after one push")
    }

    /// How many store calls one sync costs (each is a round trip to CloudKit on a phone), for 1 and 3 groups.
    func testSyncCostPerGroup() async throws {
        let (a, b, _, readB) = try await pair()
        b.toggleToday(habit: readB.id)
        db.resetCalls(); await b.syncGroups(force: true); let writer1 = db.calls
        db.resetCalls(); await a.refreshFeed(); let reader1 = db.calls
        for name in ["Walk", "Water"] {                          // two more groups that A owns alone
            let h = Habit(name: name, emoji: "💧")
            a.upsertHabit(h)
            if let g = a.createSharedStreak(habit: h.id, startDay: a.todayKey) { _ = await a.startInvite(sharedStreak: g.id) }
        }
        await a.syncGroups(force: true)
        db.resetCalls(); await a.refreshFeed(); let reader3 = db.calls
        print("SYNC-COST writer(1 group)=\(writer1) reader-refresh(1 group)=\(reader1) reader-refresh(3 groups)=\(reader3)")
        XCTAssertGreaterThan(reader3, reader1, "every group costs calls on each refresh")
    }
}
