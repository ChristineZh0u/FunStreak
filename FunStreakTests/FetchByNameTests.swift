import XCTest
@testable import FunStreak

/// docs/FETCH_BY_NAME_PLAN.md: derived record names, one fetch for everyone, old and new phones side by side.
final class FetchByNameTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    /// What an older build does: it never uses derived names (it keeps its random ones and merges as before).
    func makeOld(_ p: PPhone, _ id: UUID) {
        for kind in ["member", "react", "comment"] { p.sync.byName.derivedDenied.insert("\(id.uuidString)|_\(p.user.lowercased())|\(kind)") }
    }

    func converge(_ phones: [PPhone], rounds: Int = 3) async {
        for _ in 0..<rounds { for p in phones { _ = await p.sync.reconcileAll() } }
    }

    /// Owner A and the named others, all joined. `old`: names of phones that behave like an older build from the start.
    func group(_ names: [String], old: Set<String> = []) async throws -> (PPhone, [PPhone], UUID) {
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                            startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        if old.contains("A") { makeOld(a, id) }
        try await a.sync.share(id)
        let link = JoinLink.parse(try a.sync.link(id).url)!
        var others: [PPhone] = []
        for n in names {
            clock.date = clock.date.addingTimeInterval(60)
            let p = PPhone(n, db: db, clock: clock)
            if old.contains(n) { makeOld(p, id) }
            try await p.sync.requestJoin(try await p.sync.openInvite(link), habit: p.habit("Read").id)
            await converge([a], rounds: 1)
            try await a.sync.answer(id, request: "_" + n.lowercased(), yes: true)
            others.append(p)
        }
        await converge([a] + others)
        return (a, others, id)
    }

    func like(_ p: PPhone, _ id: UUID, item: String = "item") async throws {
        p.sync.toggleLike(id, item: item, itemDay: p.today)
        try await p.sync.saveReactions(id)
    }

    func records(prefix: String) -> [String] { db.records.keys.filter { $0.hasPrefix(prefix) } }

    // MARK: derived names

    func testNewBuildsWriteDerivedNamesAndRemoveTheRandomOnes() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        let k = try a.sync.streakKey(id, generation: 1)
        try await like(b, id)
        await converge([a, b])
        let names = Set(db.records.keys)
        XCTAssertTrue(names.contains(k.memberName("_a")) && names.contains(k.memberName("_b")))
        XCTAssertTrue(names.contains(k.reactName("_b")))
        XCTAssertEqual(a.streak(id)?.pub?.myRecordName, k.memberName("_a"))
        // The old random member record of B is gone once the derived one is saved.
        let memberRecords = db.records.values.filter { $0.box.creator == "_b" && $0.box.tag == k.tag }
        XCTAssertEqual(memberRecords.count, 1)
    }

    func testNewReadersMakeNoQueriesForOthersWhenEveryoneIsNew() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let b = ps[0], c = ps[1]
        try await like(b, id)
        try await like(c, id)
        await converge([a, b, c])
        clock.date = clock.date.addingTimeInterval(30)
        a.sync.byName.fetchCalls = 0; a.sync.byName.queryCalls = 0
        await a.sync.readReactions(id)
        await a.sync.readComments(id)
        _ = try await a.sync.importOthers(id)
        XCTAssertEqual(a.sync.byName.fetchCalls, 1, "one fetch for members, likes and comments of everyone")
        XCTAssertLessThanOrEqual(a.sync.byName.queryCalls, 2, "only people who never commented are asked (and not every time)")
        // Asked again right away: nothing is queried for people with nothing written.
        a.sync.byName.queryCalls = 0
        await a.sync.readComments(id)
        XCTAssertEqual(a.sync.byName.queryCalls, 0, "a missing comments record is not queried every sync")
        XCTAssertEqual(Set(a.sync.likers(id, item: "item")), ["_b", "_c"])
    }

    // MARK: old and new together

    func testAnOldWriterIsReadByANewReaderThroughTheFallback() async throws {
        let (a, ps, id) = try await group(["B"], old: ["B"])
        let b = ps[0]
        let k = try a.sync.streakKey(id, generation: 1)
        try await like(b, id)
        await converge([a, b])
        XCTAssertFalse(db.records.keys.contains(k.memberName("_b")), "the old build wrote a random name")
        a.sync.byName.queryCalls = 0
        clock.date = clock.date.addingTimeInterval(30)
        await a.sync.readReactions(id)
        XCTAssertGreaterThan(a.sync.byName.queryCalls, 0, "fallback query for the old-name member")
        XCTAssertEqual(a.sync.likers(id, item: "item"), ["_b"])
        XCTAssertNotEqual(a.streak(id)?.members.first { $0.userID == "_b" }?.habitID, SharedStreakSharing.noHabit, "its member record is read too")
    }

    func testAMixedStreakShowsEveryoneToEveryone() async throws {
        let (a, ps, id) = try await group(["B", "C"], old: ["B"])
        let b = ps[0], c = ps[1]
        try await like(a, id)
        try await like(b, id)
        try await like(c, id)
        await converge([a, b, c])
        clock.date = clock.date.addingTimeInterval(30)
        for p in [a, b, c] { await p.sync.readReactions(id) }
        for p in [a, b, c] { XCTAssertEqual(Set(p.sync.likers(id, item: "item")), ["_a", "_b", "_c"], p.user) }
    }

    func testAnOldPhoneReadsANewWritersRecordsByTheTag() async throws {
        let (a, ps, id) = try await group(["B"], old: ["B"])
        let b = ps[0]
        try await like(a, id)                                        // A is new: a derived name
        await converge([a, b])
        clock.date = clock.date.addingTimeInterval(30)
        // B behaves like an old build: it never fetches by name, only queries by tag and creator.
        let k = try b.sync.streakKey(id, generation: 1)
        let seen = try await b.sync.store.query(tag: k.reactTag, creator: "_a")
        XCTAssertEqual(seen.count, 1, "the tag query finds the derived record like any other")
    }

    func testAPersonMovingFromAnOldToANewBuildKeepsEveryLike() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        let k = try a.sync.streakKey(id, generation: 1)
        let pair = "\(id.uuidString)|_b|react"
        b.sync.byName.derivedDenied.insert(pair)                    // still the old build: a random name
        try await like(b, id, item: "one")
        XCTAssertFalse(db.records.keys.contains(k.reactName("_b")))
        b.sync.byName.derivedDenied.remove(pair)                    // updated: derived names from now on
        try await like(b, id, item: "three")
        await converge([a, b])
        let mine = db.records.values.filter { $0.box.creator == "_b" && $0.box.tag == k.reactTag }
        XCTAssertEqual(mine.map(\.box.recordName), [k.reactName("_b")], "one record, the derived one; the random one is deleted")
        let live = Set((b.streak(id)?.pub?.myLikes ?? [:]).filter(\.value.on).keys)
        XCTAssertTrue(live.isSuperset(of: ["one", "three"]), "no like lost: \(live)")
        clock.date = clock.date.addingTimeInterval(30)
        await a.sync.readReactions(id)
        XCTAssertEqual(a.sync.likers(id, item: "one"), ["_b"])
    }

    // MARK: squatting

    func testAStrangerHoldingMyDerivedNameCannotHideMeOrBreakMe() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        let k = try a.sync.streakKey(id, generation: 1)
        // B (a key holder) takes A's derived likes name before A has ever liked anything.
        try await b.sync.store.save(recordName: k.reactName("_a"), tag: k.reactTag, box: Data([1, 2, 3]))
        try await like(a, id)                                       // A's write is refused, so A keeps a random name
        XCTAssertTrue(a.sync.byName.derivedDenied.contains("\(id.uuidString)|_a|react"))
        XCTAssertNotEqual(a.streak(id)?.pub?.reactRecordName, k.reactName("_a"))
        clock.date = clock.date.addingTimeInterval(30)
        await b.sync.readReactions(id)
        XCTAssertEqual(b.sync.likers(id, item: "item"), ["_a"], "B still reads A through the query")
        XCTAssertTrue(b.sync.byName.squatted.contains { $0.hasSuffix("|_a|react") }, "B stops trusting the squatted name")
    }

    // MARK: deletes and the photo list

    func testALateDeleteNeverRemovesARecordThatWasWrittenAgain() async throws {
        let (a, _, id) = try await group(["B"])
        let k = try a.sync.streakKey(id, generation: 1)
        let name = k.memberName("_a")
        a.data.recordDeletes = [name]
        a.sync.edit(id) { $0.pub?.publishedDigest = nil }
        try await a.sync.publishMine(id)
        XCTAssertFalse(a.data.recordDeletes.contains(name), "saving a name takes it out of the delete queue")
        await a.sync.flushDeletes()
        XCTAssertNotNil(db.records[name], "the live record is still there")
    }

    func testTheMemberRecordListsOnlyThePhotosOfTheLast62Days() async throws {
        let (a, _, id) = try await group(["B"])
        let k = try a.sync.streakKey(id, generation: 1)
        let today = a.today
        a.sync.edit(id) { st in
            st.pub?.myPhotos = [PhotoRef(day: today, name: "p-new", gen: 1, rev: 1, caption: nil, image: nil),
                                PhotoRef(day: today.adding(-61), name: "p-edge", gen: 1, rev: 1, caption: nil, image: nil),
                                PhotoRef(day: today.adding(-100), name: "p-old", gen: 1, rev: 1, caption: nil, image: nil)]
            st.pub?.publishedDigest = nil
        }
        try await a.sync.publishMine(id)
        let stored = try XCTUnwrap(db.records[a.streak(id)?.pub?.myRecordName ?? ""]?.box)
        let outer: PublicEnvelope = try XCTUnwrap(SharedCodec.decode(stored.box))
        let plain = try Box.open(outer.body, key: k.encKey, context: BoxContext(tag: k.tag, recordName: stored.recordName,
                                                                                kind: PublicEnvelope.member, generation: k.generation))
        let payload: MemberPayload = try XCTUnwrap(SharedCodec.decode(plain))
        XCTAssertEqual(Set((payload.photos ?? []).map(\.name)), ["p-new", "p-edge"])
        XCTAssertEqual(Set(a.streak(id)?.pub?.myPhotos.map(\.name) ?? []), ["p-new", "p-edge", "p-old"],
                       "the local list keeps every photo, so an old one can still be deleted by name")
    }
}
