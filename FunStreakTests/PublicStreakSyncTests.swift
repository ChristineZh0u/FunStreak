import XCTest
@testable import FunStreak

/// Plan B P3: share, invite link, join request, owner Yes/No, signed hubs, member records, both phones agree.
/// Placeholder people: A (owner), B, C. All on the fake public DB.
final class PublicStreakSyncTests: XCTestCase {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    final class PPhone: LocalStore {
        let user: UserID
        var data = AppData()
        let keys = InMemoryKeyStore()
        var sync: PublicStreakSync!
        static let tz = TimeZone(identifier: "America/Los_Angeles")!

        init(_ user: UserID, db: InMemoryPublicDB, clock: TestClock) {
            self.user = user
            sync = PublicStreakSync(store: db.store(for: "_" + user.lowercased()), local: self, keys: keys, now: { clock.date },
                                    timeZone: Self.tz, displayName: { user },
                                    photos: PhotoFiles(root: FileManager.default.temporaryDirectory
                                        .appendingPathComponent("fs-photos-\(UUID().uuidString)", isDirectory: true)))
        }
        var snapshot: AppData { data }
        func update(_ change: (inout AppData) -> Void) { change(&data) }

        var today: LocalDay { sync.today }
        func streak(_ id: UUID) -> SharedStreak? { data.sharedStreaks.first { $0.id == id } }
        func habit(_ name: String) -> Habit {
            let h = Habit(name: name, emoji: "📖")
            data.habits.append(h)
            return h
        }
        func checkIn(_ h: Habit) {
            data.results.append(DayResult(memberID: AppData.meID, habitID: h.id, day: today, status: .done, updatedAt: Date(),
                                          timeZoneID: Self.tz.identifier))
        }
        func status(_ id: UUID) -> SharedStreakStatus {
            var s = streak(id)!
            for i in s.members.indices where s.members[i].memberID == AppData.meID {
                s.members[i].heartbeatDays.formUnion((0...30).map { today.adding(-$0) })
            }
            return SharedStreakRules().status(s, results: ResultIndex.index(data.results), now: sync.now(), today: today)
        }
    }

    func converge(_ phones: [PPhone], rounds: Int = 4) async {
        for _ in 0..<rounds {
            for p in phones {
                for (id, e) in await p.sync.reconcileAll() { XCTFail("\(p.user) \(id): \(e)") }
            }
        }
    }

    /// A makes "Read Together" and shares it on the public DB.
    func owner() async throws -> (PPhone, UUID, Habit) {
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id, joinDay: a.today, isCreator: true,
                                    timeZoneID: PPhone.tz.identifier, heartbeatDays: [a.today])
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [me], createdDay: a.today)]
        try await a.sync.share(id)
        return (a, id, read)
    }

    func pair() async throws -> (PPhone, PPhone, UUID, Habit, Habit) {
        let (a, id, readA) = try await owner()
        let b = PPhone("B", db: db, clock: clock)
        let readB = b.habit("Read")
        let link = JoinLink.parse(try a.sync.link(id).url)!
        let pending = try await b.sync.openInvite(link)
        try await b.sync.requestJoin(pending, habit: readB.id)
        await converge([a])
        try await a.sync.answer(id, request: "_b", yes: true)
        await converge([a, b])
        return (a, b, id, readA, readB)
    }

    func testShareWritesInviteHubAndMyRecordAndTheLinkHasNoStreakKey() async throws {
        let (a, id, _) = try await owner()
        let pub = try XCTUnwrap(a.streak(id)?.pub)
        XCTAssertTrue(pub.isOwner)
        XCTAssertEqual(pub.roster.map(\.userID), ["_a"])
        XCTAssertEqual(db.records.count, 3, "invite, hub, my member record")
        let k = try a.sync.streakKey(id, generation: 1)
        let url = try a.sync.link(id).url.absoluteString
        XCTAssertFalse(url.contains(JoinLink.b64url(k.raw)), "the streak key is never in the link")
        XCTAssertFalse(db.records.values.contains { $0.box.box.range(of: k.raw) != nil }, "nor in any record")
        XCTAssertFalse(db.records.values.contains { String(decoding: $0.box.box, as: UTF8.self).contains("Read Together") }, "names are sealed")
    }

    func testALinkHolderSeesOnlyTheInviteNotTheStreak() async throws {
        let (a, id, readA) = try await owner()
        a.checkIn(readA)
        await converge([a])
        let c = PPhone("C", db: db, clock: clock)
        let pending = try await c.sync.openInvite(JoinLink.parse(try a.sync.link(id).url)!)
        XCTAssertEqual(pending.goal.name, "Read Together")
        XCTAssertEqual(pending.ownerName, "A")
        XCTAssertEqual(pending.ownerUserID, "_a")
        // C asks to join; until A says Yes, C has no streak key and cannot read anything.
        try await c.sync.requestJoin(pending, habit: c.habit("Read").id)
        await converge([c])
        XCTAssertEqual(c.streak(id)?.pub?.joinState, .requested)
        XCTAssertNil(c.keys.get(KeyAccount.streakKey(id, generation: 1)))
        XCTAssertEqual(c.streak(id)?.members.count, 1, "no one else's data")
    }

    func testOwnerYesLetsThemInAndBothPhonesAgree() async throws {
        let (a, b, id, readA, readB) = try await pair()
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .joined)
        XCTAssertEqual(a.streak(id)?.members.count, 2)
        XCTAssertEqual(b.streak(id)?.members.count, 2)
        XCTAssertEqual(a.streak(id)?.members.first { $0.userID == "_b" }?.habitID, readB.id, "A counts B's own linked habit")
        XCTAssertEqual(b.streak(id)?.pub?.roster.count, 2, "B read the signed hub")
        clock.advance(days: 1)
        a.checkIn(readA); b.checkIn(readB)
        await converge([a, b])
        clock.advance(days: 2)
        await converge([a, b])
        XCTAssertEqual(a.status(id).current, 1)
        XCTAssertEqual(b.status(id).current, 1, "the same result on both phones")
    }

    func testOwnerNoKeepsThemOut() async throws {
        let (a, id, _) = try await owner()
        let b = PPhone("B", db: db, clock: clock)
        try await b.sync.requestJoin(try await b.sync.openInvite(JoinLink.parse(try a.sync.link(id).url)!), habit: b.habit("Read").id)
        await converge([a])
        XCTAssertEqual(a.streak(id)?.pub?.requests.map(\.name), ["B"], "A sees the request with B's own name")
        try await a.sync.answer(id, request: "_b", yes: false)
        await converge([a, b])
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .declined)
        XCTAssertNil(b.keys.get(KeyAccount.streakKey(id, generation: 1)))
        XCTAssertEqual(a.streak(id)?.pub?.requests, [], "answered")
        XCTAssertEqual(a.streak(id)?.members.count, 1)
    }

    func testAHubSignedByAnyoneButThePinnedOwnerIsIgnored() async throws {
        let (a, b, id, _, _) = try await pair()
        // B holds the streak key and forges a hub that names B as the only member, signed with B's own key.
        let k = try b.sync.streakKey(id, generation: 1)
        let forger = try b.sync.identity(id)
        let goal = SharedRecordRules.payload(b.streak(id)!, owner: "_b")
        let hub = HubPayload(streakID: id.uuidString, goal: goal, roster: [], periods: .init(streakID: id.uuidString, runs: []))
        let name = "forged"
        let sealed = try Box.seal(SharedCodec.encode(hub), key: k.encKey,
                                  context: BoxContext(tag: k.tag, recordName: name, kind: PublicEnvelope.hub, generation: 1, epoch: 99))
        let env = try SignedEnvelope.sign(sealed: sealed, tag: k.tag, generation: 1, epoch: 99, by: forger)
        try await db.store(for: "_b").save(recordName: name, tag: k.tag,
                                            box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.hub, body: try env.encoded())))
        let c = PPhone("C", db: db, clock: clock)
        _ = c
        await converge([a, b])
        XCTAssertEqual(b.streak(id)?.pub?.roster.count, 2, "B's own phone still follows A's signed hub")
        XCTAssertLessThan(b.streak(id)?.pub?.epoch ?? 0, 99)
        XCTAssertEqual(a.streak(id)?.members.count, 2)
    }

    func testAMemberRecordUnderAnotherSigningKeyIsIgnored() async throws {
        let (a, b, id, _, readB) = try await pair()
        // A stranger with no key cannot write a readable box; a member's box with the wrong signing key is dropped.
        let k = try b.sync.streakKey(id, generation: 1)
        let wrong = MemberPayload(streakID: id.uuidString, signingKey: StreakIdentity.random().signingPublic,
                                  link: StreakLinkPayload(streakID: id.uuidString, habitID: UUID(), name: "evil", joinDay: b.today,
                                                          timeZoneID: "UTC"), heartbeat: [], results: [], exceptions: [])
        let name = "b-wrong"
        let sealed = try Box.seal(SharedCodec.encode(wrong), key: k.encKey,
                                  context: BoxContext(tag: k.tag, recordName: name, kind: PublicEnvelope.member, generation: 1))
        clock.date = clock.date.addingTimeInterval(60)                // newer than B's real record
        try await db.store(for: "_b").save(recordName: name, tag: k.tag,
                                            box: SharedCodec.encode(PublicEnvelope(k: PublicEnvelope.member, body: sealed)))
        await converge([a])
        XCTAssertEqual(a.streak(id)?.members.first { $0.userID == "_b" }?.habitID, readB.id, "the real record still counts")
    }

    func testAQueryThatLagsNeverDropsAnyone() async throws {
        let (a, b, id, _, _) = try await pair()
        db.queryLag = 3
        clock.advance(days: 1)
        await converge([a, b], rounds: 1)
        XCTAssertEqual(a.streak(id)?.members.count, 2, "missing from a query is not 'gone'")
        XCTAssertEqual(b.streak(id)?.pub?.roster.count, 2)
    }

    func testTheApprovalArrivesLateWhenTheInviteQueryLags() async throws {
        let (a, id, _) = try await owner()
        let b = PPhone("B", db: db, clock: clock)
        try await b.sync.requestJoin(try await b.sync.openInvite(JoinLink.parse(try a.sync.link(id).url)!), habit: b.habit("Read").id)
        await converge([a])
        db.queryLag = 2
        try await a.sync.answer(id, request: "_b", yes: true)
        await converge([b], rounds: 1)
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .requested, "not visible yet")
        await converge([b], rounds: 3)
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .joined)
    }

    func testAGarbledOrResetInviteIsNotFound() async throws {
        let (_, _, _) = try await owner()
        let c = PPhone("C", db: db, clock: clock)
        let fake = JoinLink(secret: .random(), ownerSigningKey: StreakIdentity.random().signingPublic)
        do { _ = try await c.sync.openInvite(fake); XCTFail() } catch PublicSyncError.inviteNotFound {}
    }

    func testAFloodUnderTheJoinTagCannotHideTheInvite() async throws {
        let (a, id, _) = try await owner()
        let link = JoinLink.parse(try a.sync.link(id).url)!
        XCTAssertEqual(link.ownerUserID, "_a", "the owner's iCloud ID is in the link")
        db.flood(tag: link.secret.joinTag, count: 2000, by: "_troll")     // more than the fallback scan reads
        let c = PPhone("C", db: db, clock: clock)
        let pending = try await c.sync.openInvite(link)
        XCTAssertEqual(pending.goal.name, "Read Together", "found by tag + creator")
    }

    func testAnOpenedLinkForAStreakIAmInSaysSo() async throws {
        let (a, b, id, _, _) = try await pair()
        do { _ = try await b.sync.openInvite(JoinLink.parse(try a.sync.link(id).url)!); XCTFail() } catch PublicSyncError.alreadyMember {}
    }

    func testTheOwnerHasNineteenPlacesForOthers() async throws {
        let (a, id, _) = try await owner()
        let link = JoinLink.parse(try a.sync.link(id).url)!
        var phones: [PPhone] = []
        for n in 1...20 {
            let p = PPhone("P\(n)", db: db, clock: clock)
            try await p.sync.requestJoin(try await p.sync.openInvite(link), habit: p.habit("Read").id)
            phones.append(p)
        }
        await converge([a], rounds: 1)
        XCTAssertEqual(a.streak(id)?.pub?.requests.count, 20)
        for n in 1...19 { try await a.sync.answer(id, request: "_p\(n)", yes: true) }
        do { try await a.sync.answer(id, request: "_p20", yes: true); XCTFail("twenty-first") } catch PublicSyncError.full {}
    }

    func testAJunkFloodUnderTheStreakTagDoesNotChangeAnything() async throws {
        let (a, b, id, _, _) = try await pair()
        let k = try a.sync.streakKey(id, generation: 1)
        db.flood(tag: k.tag, count: 300, by: "_troll")
        await converge([a, b])
        XCTAssertEqual(a.streak(id)?.members.count, 2)
        XCTAssertEqual(b.streak(id)?.members.count, 2)
    }

    /// Bug build 90: the owner never saw a request and nothing said why. Every check now leaves a visible record.
    func testOwnerCheckRecordsWhatItFoundAndWhyItFailed() async throws {
        let (a, id, _) = try await owner()
        let b = PPhone("B", db: db, clock: clock)
        try await b.sync.requestJoin(try await b.sync.openInvite(JoinLink.parse(try a.sync.link(id).url)!), habit: b.habit("Read").id)
        await converge([a])
        let ok = try XCTUnwrap(a.streak(id)?.pub?.requestCheck)
        XCTAssertEqual(ok.shown, 1)
        XCTAssertEqual(ok.listed, 1, "B's request (requests have their own tag; my invite is under the join tag)")
        XCTAssertNil(ok.error)
        XCTAssertNil(ok.push)
        // A failed check is shown, not swallowed.
        db.failNext = .schemaNotReady
        let failures = await a.sync.reconcileAll()
        XCTAssertFalse(failures.isEmpty)
        XCTAssertNotNil(a.streak(id)?.pub?.requestCheck?.error)
    }

    /// The debug report is read by a person and sent by e-mail: it carries no names, notes, keys or record names.
    func testDebugReportHasNoHabitNameNoteMemberNameOrRecordName() {
        let record = "9F8E7D6C-1234-4ABC-9DEF-0123456789AB"
        var pub = PublicShare(myUserID: "_0123456789abcdef0123456789abcdef", ownerUserID: "_0123456789abcdef0123456789abcdef",
                              ownerSigningKey: Data(repeating: 7, count: 32), joinTag: "tag0123456789abcdef0123456789ab",
                              joinState: .joined, myRecordName: record, requestRecordName: record)
        pub.requestCheck = RequestCheck(at: clock.date, listed: 2, shown: 1, skippedUnreadable: 1,
                                        error: "public query: record \(record) owner _0123456789abcdef0123456789abcdef failed", push: nil)
        let members = [SharedStreakMember(memberID: UUID(), userID: "_0123456789abcdef0123456789abcdef", name: "Zelda Memberson",
                                          habitID: UUID(), joinDay: LocalDay(year: 2026, month: 12, day: 1), timeZoneID: "UTC")]
        var s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Secret Habit Name", emoji: "📖", schedule: .daily,
                                                               startDay: LocalDay(year: 2026, month: 12, day: 1), firstWeekday: 2),
                             members: members, createdDay: LocalDay(year: 2026, month: 12, day: 1))
        s.pub = pub
        let env = DebugReport.Environment(version: "1.0", build: "92", os: "iOS 18", device: "iPhone15,2", locale: "en_US",
                                          timeZone: "UTC", iCloud: "signed in", cloudKit: "Production")
        let text = DebugReport.text(env, streaks: [s], errors: ["CKErrorDomain 12 invalidArguments for \(record)"], salt: "salt")
        for secret in ["Secret Habit Name", "Zelda", "Memberson", record, "0123456789abcdef", "tag0123", "📖"] {
            XCTAssertFalse(text.contains(secret), "leaked: \(secret)")
        }
        XCTAssertTrue(text.contains("2 listed, 1 shown, 1 unreadable"))
        XCTAssertTrue(text.contains("owner"))
        XCTAssertTrue(text.contains("1.0 (92)"))
    }
}
