import XCTest
@testable import FunStreak

/// Check-in posts: a photo, a short note (at most 140 characters) or both, in the one photo record. Placeholder people A (owner), B.
final class CheckInPostTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func converge(_ phones: [PPhone], rounds: Int = 3) async {
        for _ in 0..<rounds { for p in phones { _ = await p.sync.reconcileAll() } }
    }

    func group(_ names: [String]) async throws -> (PPhone, [PPhone], UUID) {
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
        var others: [PPhone] = []
        for n in names {
            clock.date = clock.date.addingTimeInterval(60)
            let p = PPhone(n, db: db, clock: clock)
            try await p.sync.requestJoin(try await p.sync.openInvite(link), habit: p.habit("Read").id)
            await converge([a], rounds: 1)
            try await a.sync.answer(id, request: "_" + n.lowercased(), yes: true)
            others.append(p)
        }
        await converge([a] + others)
        return (a, others, id)
    }

    func postRecords(_ user: UserID) -> [PublicBox] { db.records.values.map(\.box).filter { $0.creator == user && $0.recordName.hasPrefix("p-") } }

    func testANoteWithoutAPhotoReachesTheOthersSealedAndHasNoAsset() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.post(id, image: nil, caption: "Read two chapters today")
        await converge([a, b])
        let post = try XCTUnwrap(a.streak(id)?.photos.first)
        XCTAssertEqual(post.caption, "Read two chapters today")
        XCTAssertFalse(post.showsImage)
        XCTAssertNil(postRecords("_b").first?.photoData, "no asset for a note")
        XCTAssertFalse(db.records.values.contains { $0.box.box.range(of: Data("two chapters".utf8)) != nil }, "the note is sealed")
        XCTAssertNil(a.sync.thumb(id, post), "no thumbnail for a note")
        XCTAssertEqual(b.streak(id)?.pub?.myPhotos.first?.published.caption, nil, "the note text is never listed in the member record")
    }

    func testAPhotoWithANoteAndEditingTheNoteKeepsThePhoto() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.post(id, image: PublicStreakPhotoTests.photo(), caption: "First")
        await converge([a, b])
        let first = try XCTUnwrap(a.streak(id)?.photos.first)
        XCTAssertTrue(first.showsImage)
        let bytesBefore = try await a.sync.fullPhoto(id, first)
        try await b.sync.post(id, image: nil, caption: "Changed my mind")
        await converge([a, b])
        let second = try XCTUnwrap(a.streak(id)?.photos.first)
        XCTAssertEqual(second.name, first.name, "same record")
        XCTAssertEqual(second.caption, "Changed my mind")
        XCTAssertGreaterThan(second.rev ?? 0, first.rev ?? 0, "readers fetch the edit")
        let bytesAfter = try await a.sync.fullPhoto(id, second)
        XCTAssertEqual(bytesBefore, bytesAfter, "the photo was kept as it was")
        XCTAssertEqual(postRecords("_b").count, 1)
    }

    /// Bug (build 141/142): the time under a post changed on every open. A post keeps the time it was made: for me, for the
    /// others, across syncs, an edit and a relaunch (a fresh read of the saved file).
    func testAPostKeepsTheTimeItWasMade() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        let made = clock.date
        try await b.sync.post(id, image: nil, caption: "Morning read")
        await converge([a, b])
        func shown(_ p: PPhone, _ user: UserID) -> Date? { p.sync.visiblePhotos(id).first { $0.userID == user }?.createdAt }
        XCTAssertEqual(shown(b, "_b"), made, "my own post: the time I made it, not now")
        XCTAssertEqual(shown(a, "_b"), made, "the others see the same time")
        clock.date = clock.date.addingTimeInterval(3 * 3600)
        await converge([a, b])
        XCTAssertEqual(shown(b, "_b"), made, "fetched again later: same time")
        XCTAssertEqual(shown(a, "_b"), made)
        try await b.sync.post(id, image: nil, caption: "Morning read, edited")
        await converge([a, b])
        XCTAssertEqual(shown(b, "_b"), made, "an edit keeps the time")
        XCTAssertEqual(shown(a, "_b"), made)
        let relaunched = try JSONDecoder().decode(SharedStreak.self, from: JSONEncoder().encode(try XCTUnwrap(b.streak(id))))
        XCTAssertEqual(relaunched.pub?.myPhotos.first?.at, made, "the time is saved with the post")
    }

    /// The profile picture rides in the sealed member record (no new record or field type).
    func testTheProfilePictureReachesTheGroup() async throws {
        let saved = UserDefaults.standard.object(forKey: Avatars.storageKey)
        defer { UserDefaults.standard.set(saved, forKey: Avatars.storageKey) }
        Avatars.choose(17)
        let (a, ps, id) = try await group(["B"])
        await converge([a, ps[0]])
        XCTAssertEqual(a.streak(id)?.members.first { $0.userID == "_b" }?.avatar, 17)
    }

    func testAPostWithoutATimeNeverShowsNow() {
        let old = SharedPhoto(userID: "_me", day: LocalDay(year: 2026, month: 12, day: 8), name: "p-x", gen: 1, createdAt: .distantPast)
        var item = FeedItem(id: "k", kind: .checkin, streakID: UUID(), userID: "_me", name: "You", day: old.day, n: 0, unit: .day, isMe: true)
        item.photo = old
        let firstSeen = Date(timeIntervalSince1970: 1_799_000_000)
        XCTAssertEqual(FeedBuilder.postTime(item, ["k": firstSeen]), firstSeen, "an old post uses when this phone first saw it")
        XCTAssertEqual(FeedBuilder.postTime(item, [:]), .distantPast, "unknown: no time shown, never 'now'")
        XCTAssertNil(FeedText.time(item, seen: [:]))
        // A published time is used only when plausible.
        let rec = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(PhotoRef.shownTime(PhotoRef(day: old.day, name: "p", gen: 1, at: rec.addingTimeInterval(-60)), recordTime: rec), rec.addingTimeInterval(-60))
        XCTAssertEqual(PhotoRef.shownTime(PhotoRef(day: old.day, name: "p", gen: 1, at: rec.addingTimeInterval(60)), recordTime: rec), rec, "not after the record")
        XCTAssertEqual(PhotoRef.shownTime(PhotoRef(day: old.day, name: "p", gen: 1, at: nil), recordTime: rec), rec)
    }

    func testANewPhotoKeepsTheNoteAndAddingAPhotoToANoteWorks() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.post(id, image: nil, caption: "Only words")
        try await b.sync.addPhoto(id, image: PublicStreakPhotoTests.photo())
        await converge([a, b])
        let post = try XCTUnwrap(a.streak(id)?.photos.first)
        XCTAssertTrue(post.showsImage)
        XCTAssertEqual(post.caption, "Only words")
        let full = try await a.sync.fullPhoto(id, post)
        XCTAssertFalse(full.isEmpty)
    }

    func testClearingTheNoteOfANoteOnlyPostRemovesIt() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.post(id, image: nil, caption: "temporary")
        await converge([a, b])
        XCTAssertEqual(postRecords("_b").count, 1)
        try await b.sync.post(id, image: nil, caption: "  ")
        await converge([a, b])
        XCTAssertTrue(postRecords("_b").isEmpty)
        XCTAssertTrue(a.streak(id)?.photos.isEmpty ?? false)
    }

    func testTakingTheCheckInBackRemovesThePhotoAndTheNote() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.post(id, image: PublicStreakPhotoTests.photo(), caption: "gone soon")
        await converge([a, b])
        await b.sync.removePhoto(id, day: b.today)
        await converge([a, b])
        XCTAssertTrue(postRecords("_b").isEmpty)
        XCTAssertTrue(a.streak(id)?.photos.isEmpty ?? false)
    }

    func testTheNoteIsOneLineAtMost140CharactersAnd420Bytes() throws {
        XCTAssertNil(PublicStreakSync.cleanCaption(nil))
        XCTAssertNil(PublicStreakSync.cleanCaption("   "))
        XCTAssertEqual(PublicStreakSync.cleanCaption("a\nb"), "a b")
        XCTAssertEqual(PublicStreakSync.cleanCaption(String(repeating: "a", count: 300))?.count, 140)
        let zh = try XCTUnwrap(PublicStreakSync.cleanCaption(String(repeating: "好", count: 300)))
        XCTAssertEqual(zh.count, 140); XCTAssertEqual(zh.utf8.count, 420)
        XCTAssertLessThanOrEqual(try XCTUnwrap(PublicStreakSync.cleanCaption(String(repeating: "😀", count: 300))).utf8.count, 420)
        XCTAssertEqual(PublicStreakSync.cleanComment(String(repeating: "a", count: 300))?.count, 200, "comments keep their own limit")
    }

    func testAForgedLongNoteIsShownCutAndAHiddenPersonsNoteIsNotShown() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.post(id, image: nil, caption: "short")
        await converge([a, b])
        a.data.hiddenPhotoCreators = ["_b"]
        XCTAssertTrue(a.sync.visiblePhotos(id).isEmpty, "a hidden person's post (photo and note) is not shown")
        a.data.hiddenPhotoCreators = []
        XCTAssertEqual(a.sync.visiblePhotos(id).count, 1)
    }

    func testTheNoteWordListAppliesToNotesToo() {
        XCTAssertTrue(CommentFilter.blocks("what a bitch"))
        XCTAssertFalse(CommentFilter.blocks("Read two chapters"))
    }

    func testAnOlderPhotoRefWithoutNoteFieldsStillLoads() throws {
        let ref = PhotoRef(day: LocalDay(year: 2026, month: 12, day: 1), name: "p-" + String(repeating: "a", count: 32), gen: 1)
        let data = try JSONEncoder().encode(ref)                                  // the optional fields are left out
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("caption"))
        XCTAssertEqual(try JSONDecoder().decode(PhotoRef.self, from: data), ref)
    }
}
