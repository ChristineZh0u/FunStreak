import CryptoKit
import XCTest
@testable import FunStreak

/// Join notifications and the required name (docs/NOTIFY_JOIN_PLAN.md). Placeholder people A (owner), B, C.
final class NotifyJoinTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func converge(_ phones: [PPhone], rounds: Int = 3) async {
        for _ in 0..<rounds { for p in phones { _ = await p.sync.reconcileAll() } }
    }

    /// A shared by A (not yet joined by anyone).
    func owned() async throws -> (PPhone, UUID, JoinLink) {
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        return (a, id, JoinLink.parse(try a.sync.link(id).url)!)
    }

    func ask(_ name: String, _ link: JoinLink) async throws -> PPhone {
        clock.date = clock.date.addingTimeInterval(60)
        let p = PPhone(name, db: db, clock: clock)
        try await p.sync.requestJoin(try await p.sync.openInvite(link), habit: p.habit("Read").id)
        return p
    }

    func recordsOf(_ user: UserID, tag: String) -> [PublicBox] { db.records.values.map(\.box).filter { $0.creator == user && $0.tag == tag } }

    // MARK: Owner alert

    func testSharingSubscribesToTheRequestAlertNotToTheInviteTag() async throws {
        let (a, id, link) = try await owned()
        XCTAssertEqual(a.streak(id)?.pub?.requestTag, link.secret.requestTag)
        let alerts = db.alertSubscriptions["_a"] ?? []
        XCTAssertTrue(alerts.contains("joinRequest:\(link.secret.requestTag)"))
        XCTAssertFalse((db.subscriptions["_a"] ?? []).contains(link.secret.joinTag), "the owner's own invite writes must not alert")
    }

    func testARequestIsSavedUnderTheRequestTagAndTheOwnerReadsIt() async throws {
        let (a, id, link) = try await owned()
        let b = try await ask("B", link)
        XCTAssertEqual(recordsOf("_b", tag: link.secret.requestTag).count, 1)
        XCTAssertTrue(recordsOf("_b", tag: link.secret.joinTag).isEmpty, "nothing of a request under the invite tag")
        await converge([a], rounds: 1)
        XCTAssertEqual(a.streak(id)?.pub?.requests.map(\.userID), ["_b"])
        _ = b
    }

    func testTheOwnerReSendsTheAlertEveryCheck() async throws {
        let (a, id, link) = try await owned()
        try await a.sync.store.unsubscribe(tag: link.secret.requestTag, alert: .joinRequest)
        XCTAssertTrue((db.alertSubscriptions["_a"] ?? []).isEmpty)
        await converge([a], rounds: 1)
        XCTAssertTrue((db.alertSubscriptions["_a"] ?? []).contains("joinRequest:\(link.secret.requestTag)"))
        XCTAssertNil(a.streak(id)?.pub?.requestCheck?.push)
    }

    // MARK: Joiner alerts

    func testTheJoinerListensForBothAnswersAndStopsAfterTheAnswer() async throws {
        let (a, id, link) = try await owned()
        let b = try await ask("B", link)
        let tags = try XCTUnwrap(b.streak(id)?.pub?.answerTags)
        XCTAssertEqual(tags.count, 2)
        var alerts = db.alertSubscriptions["_b"] ?? []
        XCTAssertTrue(alerts.contains("accepted:\(tags[0])"))
        XCTAssertTrue(alerts.contains("declined:\(tags[1])"))
        await converge([a], rounds: 1)
        try await a.sync.answer(id, request: "_b", yes: true)
        await converge([a, b])
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .joined)
        alerts = db.alertSubscriptions["_b"] ?? []
        XCTAssertFalse(alerts.contains("accepted:\(tags[0])"), "no more listening once it is answered")
        XCTAssertFalse(alerts.contains("declined:\(tags[1])"))
    }

    func testYesAndNoWriteTheirOwnAnswerRecordAfterTheInvite() async throws {
        let (a, id, link) = try await owned()
        let b = try await ask("B", link), c = try await ask("C", link)
        let bt = try XCTUnwrap(b.streak(id)?.pub?.answerTags), ct = try XCTUnwrap(c.streak(id)?.pub?.answerTags)
        await converge([a], rounds: 1)
        try await a.sync.answer(id, request: "_b", yes: true)
        try await a.sync.answer(id, request: "_c", yes: false)
        XCTAssertEqual(recordsOf("_a", tag: bt[0]).count, 1, "B's yes record")
        XCTAssertTrue(recordsOf("_a", tag: bt[1]).isEmpty, "no 'declined' record for B")
        XCTAssertEqual(recordsOf("_a", tag: ct[1]).count, 1, "C's no record")
        XCTAssertTrue(recordsOf("_a", tag: ct[0]).isEmpty)
        XCTAssertEqual(a.streak(id)?.pub?.answerRecords.count, 2)
        await converge([b, c])
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .joined)
        XCTAssertEqual(c.streak(id)?.pub?.joinState, .declined, "a No is learned from the invite")
        // the owner's tags equal the joiner's: both sides compute the same secret
        XCTAssertNotEqual(bt, ct)
    }

    func testAnAnswerRecordIsOnlyASignalAndLeavesNoReadableContent() async throws {
        let (a, id, link) = try await owned()
        let b = try await ask("B", link)
        let tags = try XCTUnwrap(b.streak(id)?.pub?.answerTags)
        await converge([a], rounds: 1)
        try await a.sync.answer(id, request: "_b", yes: true)
        let rec = try XCTUnwrap(recordsOf("_a", tag: tags[0]).first)
        let env: PublicEnvelope = try XCTUnwrap(SharedCodec.decode(rec.box))
        XCTAssertEqual(env.k, PublicEnvelope.answer)
        XCTAssertTrue(env.body.isEmpty)
    }

    func testAForgedAnswerRecordCannotAnswerForTheOwner() async throws {
        let (a, id, link) = try await owned()
        let b = try await ask("B", link)
        let tags = try XCTUnwrap(b.streak(id)?.pub?.answerTags)
        // C holds the link and knows B's public keys but not the shared secret: it cannot compute B's tags.
        let c = PPhone("C", db: db, clock: clock)
        let wrong = AnswerTags.make(mine: StreakIdentity.random().agreement, theirs: try b.sync.identity(id).agreementPublic, request: "x")
        XCTAssertNotNil(wrong)
        XCTAssertNotEqual(wrong?.yes, tags[0])
        // even a record under B's real tag only makes the app check the invite: B stays requested
        try await c.sync.store.save(recordName: "forged", tag: tags[0], box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.answer, body: Data())))
        await converge([b], rounds: 1)
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .requested)
        _ = (a, link)
    }

    func testAnswerTagsNeedTheRealKeys() throws {
        let owner = StreakIdentity.random(), joiner = StreakIdentity.random()
        let o = AnswerTags.make(mine: owner.agreement, theirs: joiner.agreementPublic, request: "r1")
        let j = AnswerTags.make(mine: joiner.agreement, theirs: owner.agreementPublic, request: "r1")
        XCTAssertEqual(o?.yes, j?.yes); XCTAssertEqual(o?.no, j?.no)
        XCTAssertNotEqual(o?.yes, o?.no)
        XCTAssertNotEqual(o?.yes, AnswerTags.make(mine: owner.agreement, theirs: joiner.agreementPublic, request: "r2")?.yes, "one pair per request")
        XCTAssertNil(AnswerTags.make(mine: owner.agreement, theirs: Data(count: 32), request: "r1"), "a low-order key gives no tag")
    }

    // MARK: Cleanup

    func testEndingDeletesTheAnswerRecordsAndDropsEverySubscription() async throws {
        let (a, id, link) = try await owned()
        let b = try await ask("B", link)
        await converge([a], rounds: 1)
        try await a.sync.answer(id, request: "_b", yes: true)
        let names = try XCTUnwrap(a.streak(id)?.pub?.answerRecords)
        XCTAssertEqual(names.count, 1)
        try await a.sync.end(id)
        await a.sync.flushDeletes()
        for n in names { XCTAssertNil(db.records[n]) }
        XCTAssertTrue((db.alertSubscriptions["_a"] ?? []).isEmpty)
        _ = b
    }

    // MARK: Name

    func testSharingAndAskingNeedAValidName() async throws {
        let a = PPhone("A", db: db, clock: clock)
        a.sync.nameReady = { false }
        let id = UUID()
        let read = a.habit("Read")
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "R", emoji: "📖", schedule: .daily, startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id, joinDay: a.today,
                                                                          isCreator: true, timeZoneID: PPhone.tz.identifier)], createdDay: a.today)]
        do { try await a.sync.share(id); XCTFail("shared without a name") } catch { XCTAssertEqual(error as? PublicSyncError, .nameRequired) }
        a.sync.nameReady = { true }
        try await a.sync.share(id)
        let link = JoinLink.parse(try a.sync.link(id).url)!
        let b = PPhone("B", db: db, clock: clock)
        b.sync.nameReady = { false }
        let pending = try await b.sync.openInvite(link)
        do { try await b.sync.requestJoin(pending, habit: b.habit("Read").id); XCTFail("asked without a name") }
        catch { XCTAssertEqual(error as? PublicSyncError, .nameRequired) }
        XCTAssertTrue(recordsOf("_b", tag: link.secret.requestTag).isEmpty, "nothing was sent")
    }

    func testNameRule() {
        XCTAssertEqual(NameRule.check("  Sam "), "Sam")
        XCTAssertEqual(NameRule.check("小明"), "小明")
        XCTAssertEqual(NameRule.check(String(repeating: "a", count: 30))?.count, 30)
        for bad in ["", "   ", "Me", "me", "ME", "我", "Someone", "某人", "!!!", String(repeating: "a", count: 31)] {
            XCTAssertNil(NameRule.check(bad), "\(bad)")
        }
    }

    func testAPlaceholderOrEmptyNameShowsAsSomeone() {
        XCTAssertEqual(NameRule.display(""), tr("Someone"))
        XCTAssertEqual(NameRule.display(nil), tr("Someone"))
        XCTAssertEqual(NameRule.display("Me"), tr("Someone"))
        XCTAssertEqual(NameRule.display("我"), tr("Someone"))
        XCTAssertEqual(NameRule.display(" Kai "), "Kai")
    }

    func testTheOwnerNeverSeesMeForARequest() async throws {
        let (a, id, link) = try await owned()
        clock.date = clock.date.addingTimeInterval(60)
        let m = PPhone("Me", db: db, clock: clock)                 // a person whose saved name is the old default
        try await m.sync.requestJoin(try await m.sync.openInvite(link), habit: m.habit("Read").id)
        await converge([a], rounds: 1)
        XCTAssertEqual(a.streak(id)?.pub?.requests.map(\.name), [tr("Someone")])
        try await a.sync.answer(id, request: "_me", yes: true)
        XCTAssertEqual(a.streak(id)?.pub?.roster.last?.name, tr("Someone"))
    }

    // MARK: Push texts

    func testEveryPushTextIsInTheCatalogWithChinese() throws {
        // The catalog is compiled into the app, so read the source file next to the tests.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("FunStreak/Localizable.xcstrings")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(json["strings"] as? [String: Any])
        for a in PushAlert.allCases {
            let entry = try XCTUnwrap(strings[a.key] as? [String: Any], a.key)
            let zh = ((entry["localizations"] as? [String: Any])?["zh-Hans"] as? [String: Any])?["stringUnit"] as? [String: Any]
            XCTAssertFalse((zh?["value"] as? String ?? "").isEmpty, "no Chinese for: \(a.key)")
        }
    }

    func testSubscriptionIDsAreDistinctPerKind() {
        let ids = Set(PushAlert.allCases.map { PublicStoreLimits.subscriptionID("t", alert: $0) } + [PublicStoreLimits.subscriptionID("t")])
        XCTAssertEqual(ids.count, 4)
        XCTAssertTrue(PushAlert.allCases.allSatisfy { PublicStoreLimits.subscriptionID("t", alert: $0).hasPrefix($0.idPrefix) })
    }
}
