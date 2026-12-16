import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FunStreak

/// Fixes from the public-DB code review (/reviews/PUBLIC_DB_CODE_REVIEW.md). Placeholder people A (owner), B, C.
final class PublicDBCodeReviewTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func converge(_ phones: [PPhone], rounds: Int = 4) async {
        for _ in 0..<rounds { for p in phones { _ = await p.sync.reconcileAll() } }
    }

    func group(_ names: [String]) async throws -> (PPhone, [PPhone], UUID, JoinLink) {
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
        return (a, others, id, link)
    }

    // #2: a photo name from another member is never a path, and a bad generation is ignored.
    func testABadPhotoNameOrGenerationIsIgnoredAndNeverTouchesFiles() async throws {
        let (a, ps, id, _) = try await group(["B"])
        let b = ps[0]
        b.data.sharedStreaks[0].pub?.myPhotos = [PhotoRef(day: b.today, name: "../../Documents/x", gen: 1),
                                                 PhotoRef(day: b.today, name: "p-" + String(repeating: "a", count: 32), gen: 9)]
        await converge([a, b])
        XCTAssertTrue(a.streak(id)?.photos.isEmpty ?? false)
        a.sync.photos.cache(Data("x".utf8), name: "../../evil", full: false)
        XCTAssertTrue(a.sync.photos.allFiles().isEmpty, "nothing written for a bad name")
        XCTAssertFalse(PhotoLimits.isValidName("p-" + String(repeating: "a", count: 31)))
        XCTAssertTrue(PhotoLimits.isValidName("p-" + String(repeating: "a", count: 32) + "-1"))
    }

    // #3: only small JPEG/HEIC thumbs; a huge declared size or another type is refused before decoding.
    func testUnsafeImagesAreRefusedBeforeDecoding() {
        func image(_ w: Int, _ h: Int, _ type: UTType) -> Data {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let out = NSMutableData()
            let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
            CGImageDestinationFinalize(dest)
            return out as Data
        }
        XCTAssertTrue(PhotoLimits.isSafeThumb(image(160, 120, .jpeg)))
        XCTAssertFalse(PhotoLimits.isSafeThumb(image(400, 300, .jpeg)), "too many pixels for a thumb")
        XCTAssertFalse(PhotoLimits.isSafeThumb(image(100, 100, .png)), "only JPEG or HEIC")
        XCTAssertFalse(SafeImage.isSafe(image(4100, 8, .jpeg), maxSide: PhotoLimits.maxPhotoPixels, maxArea: PhotoLimits.maxPhotoArea))
        XCTAssertNotNil(SafeImage.decode(image(1200, 900, .jpeg), maxSide: 4096, maxArea: 12_000_000, displayPixels: 256))
        XCTAssertThrowsError(try PhotoPrep.prepare(Data(count: PhotoPrep.maxSourceBytes + 1)))
    }

    // #4: junk under the join tag neither hides a real request nor downloads big boxes; many strangers set the flag.
    func testAJoinTagFloodCannotHideARequest() async throws {
        let (a, _, id, link) = try await group([])
        db.flood(tag: a.streak(id)!.pub!.requestTag!, count: 400, by: "_spammer")
        let b = PPhone("B", db: db, clock: clock)
        try await b.sync.requestJoin(try await b.sync.openInvite(link), habit: b.habit("Read").id)
        await converge([a], rounds: 1)
        XCTAssertEqual(a.streak(id)?.pub?.requests.map(\.userID), ["_b"], "one spammer is one candidate, not 400")

        for i in 0..<60 { db.flood(tag: a.streak(id)!.pub!.requestTag!, count: 1, by: "_s\(i)") }
        await converge([a], rounds: 1)
        XCTAssertEqual(a.streak(id)?.pub?.requestsFlooded, true, "the owner is told to reset the link")
        XCTAssertLessThanOrEqual(a.streak(id)?.pub?.requests.count ?? 99, PublicStreakSync.requestCandidates)
    }

    // #5: a missing owner hub is taken over only after 24 h over two syncs, and a failed query never counts as missing.
    func testAMissingHubIsTakenOverOnlyAfter24Hours() async throws {
        let (a, ps, id, _) = try await group(["B"])
        let b = ps[0]
        for name in a.streak(id)!.pub!.hubNames.values { try await a.sync.store.delete(recordName: name) }
        await converge([b], rounds: 2)
        XCTAssertFalse(b.streak(id)?.pub?.isOwner ?? true, "no takeover right away")
        XCTAssertNotNil(b.streak(id)?.pub?.hubMissingSince)
        clock.date = clock.date.addingTimeInterval(25 * 3600)
        db.failNext = .rateLimited
        _ = await b.sync.reconcileAll()
        XCTAssertFalse(b.streak(id)?.pub?.isOwner ?? true, "a failed query is not 'missing'")
        await converge([b], rounds: 1)
        XCTAssertTrue(b.streak(id)?.pub?.isOwner ?? false)
    }

    // #6: the old owner learns about the takeover and stops acting as owner.
    func testTheOldOwnerFollowsTheSuccessorAfterATakeover() async throws {
        let (a, ps, id, _) = try await group(["B"])
        let b = ps[0]
        let oldInvite = try XCTUnwrap(a.streak(id)?.pub?.inviteRecordName)
        clock.advance(days: 31)
        await converge([b])
        XCTAssertTrue(b.streak(id)?.pub?.isOwner ?? false)
        await converge([a], rounds: 2)
        XCTAssertFalse(a.streak(id)?.pub?.isOwner ?? true)
        XCTAssertEqual(a.streak(id)?.pub?.ownerUserID, "_b")
        XCTAssertNil(db.records[oldInvite], "the dead invite is deleted")
    }

    // #7: failed deletes are queued and retried; delete-all reports failure and keeps the keys.
    func testFailedDeletesAreRetriedAndDeleteAllReportsFailure() async throws {
        let (_, ps, id, _) = try await group(["B"])
        let b = ps[0]
        db.failNext = .rateLimited
        await b.sync.cleanUpMine(id, keepCopy: true)
        XCTAssertEqual(b.data.recordDeletes.count, 1, "the failed delete is queued, not lost")
        XCTAssertEqual(db.records.values.filter { $0.box.creator == "_b" }.count, 1)
        XCTAssertFalse(b.keys.accounts(prefix: "").isEmpty, "keys stay until the delete worked")
        b.data.sharedStreaks[0].pub?.joinState = .removed
        _ = await b.sync.reconcileAll()
        XCTAssertTrue(db.records.values.filter { $0.box.creator == "_b" }.isEmpty, "retried on the next sync")
        XCTAssertTrue(b.data.recordDeletes.isEmpty)
        XCTAssertTrue(b.keys.accounts(prefix: "").isEmpty, "then the keys go")
        XCTAssertTrue(b.data.keyCleanups.isEmpty)

        let (a2, ps2, _, _) = try await group(["C"])
        let c = ps2[0]
        let notMine = try XCTUnwrap(a2.data.sharedStreaks[0].pub?.hubRecordName)   // a delete that cannot work
        c.data.recordDeletes = [notMine]
        do { try await c.sync.deleteAllMyData(); XCTFail("should report") } catch {
            XCTAssertEqual(error as? PublicSyncError, .deleteIncomplete)
        }
        XCTAssertFalse(c.keys.accounts(prefix: "").isEmpty, "keys kept until every delete worked")
        c.data.recordDeletes = []
        try await c.sync.deleteAllMyData()
        XCTAssertTrue(c.keys.accounts(prefix: "").isEmpty)
    }

    // #8: an owner restored with an older epoch still writes a hub readers accept.
    func testARestoredOwnerWithAnOldEpochIsStillHeard() async throws {
        let (a, ps, id, _) = try await group(["B", "C"])
        a.data.sharedStreaks[0].pub?.epoch = 1
        try await a.sync.remove(id, user: "_c")
        await converge([a, ps[0]])
        XCTAssertEqual(ps[0].streak(id)?.pub?.roster.first { $0.userID == "_c" }?.state, .removed)
    }

    // #11, #13: no second request over a waiting one; someone removed before is marked when they ask again.
    func testRequestsAreNotOverwrittenAndARemovedPersonIsMarked() async throws {
        let (a, ps, id, link) = try await group(["B"])
        let c = PPhone("C", db: db, clock: clock)
        let pending = try await c.sync.openInvite(link)
        try await c.sync.requestJoin(pending, habit: c.habit("Read").id)
        do { try await c.sync.requestJoin(pending, habit: c.data.habits[0].id); XCTFail("asked twice") }
        catch { XCTAssertEqual(error as? PublicSyncError, .alreadyAsked) }

        try await a.sync.remove(id, user: "_b")
        await converge([a, ps[0]])
        let b = ps[0]
        let again = try await b.sync.openInvite(JoinLink.parse(try a.sync.link(id).url)!)
        try await b.sync.requestJoin(again, habit: b.data.habits[0].id)
        await converge([a], rounds: 1)
        XCTAssertEqual(a.streak(id)?.pub?.requests.first { $0.userID == "_b" }?.wasRemoved, true)
        XCTAssertNotNil(a.streak(id)?.pub?.requests.first?.askedAt)
    }

    // #12: a request whose invite is gone ends after 7 days.
    func testARequestWithNoInviteEndsAfter7Days() async throws {
        let (a, _, id, link) = try await group([])
        let b = PPhone("B", db: db, clock: clock)
        try await b.sync.requestJoin(try await b.sync.openInvite(link), habit: b.habit("Read").id)
        _ = try await a.sync.resetInviteLink(id)                // the old invite is deleted
        await converge([b], rounds: 1)
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .requested)
        clock.advance(days: 8)
        await converge([b], rounds: 2)
        XCTAssertEqual(b.streak(id)?.pub?.joinState, .declined)
        XCTAssertTrue(db.records.values.filter { $0.box.creator == "_b" }.isEmpty, "the request record is gone")
    }

    // #10: no empty owner ID, and a huge paste is cut before decoding.
    func testLinksWithoutAnOwnerOrHugePastesAreRefused() {
        let empty = JoinLink(secret: .random(), ownerSigningKey: StreakIdentity.random().signingPublic, ownerUserID: "")
        XCTAssertNil(JoinLink.parse(empty.url))
        let huge = String(repeating: "x", count: 1_000_000) + " " + JoinLink(secret: .random(), ownerSigningKey: StreakIdentity.random().signingPublic,
                                                                                   ownerUserID: "_a").url.absoluteString
        let start = Date()
        XCTAssertNil(JoinLink.parse(text: huge), "the link is past the 4 KB cut")
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }

    // #23: a hub cannot send a phone looking for a generation far ahead.
    func testAGenerationJumpIsRefused() async throws {
        let (_, ps, id, _) = try await group(["B"])
        let b = ps[0]
        var hub = HubPayload(streakID: id.uuidString, goal: SharedRecordRules.payload(b.streak(id)!, owner: "_a"), roster: [],
                             periods: .init(streakID: id.uuidString, runs: []))
        hub.nextGeneration = 6
        let moved = try await b.sync.moveToNextGeneration(id, hub)
        XCTAssertFalse(moved)
        XCTAssertEqual(b.streak(id)?.pub?.generation, 1)
    }

    // #16: record names and tags do not reach Copy details.
    func testScrubRemovesRecordNamesAndTags() {
        let text = "recordID=p-0123456789abcdef0123456789abcdef tag 0123456789abcdef0123456789abcdef name 3f2504e0-4f89-11d3-9a0c-0305e82c3301"
        let s = CloudErrorReport.scrub(text)
        XCTAssertFalse(s.contains("0123456789abcdef0123456789abcdef"))
        XCTAssertFalse(s.contains("3f2504e0"))
    }

    // #22: a new owner learns when older generations closed, so the key chain survives a hand-off.
    func testClosingTimesTravelInTheHub() async throws {
        let (a, ps, id, _) = try await group(["B", "C"])
        try await a.sync.remove(id, user: "_c")
        await converge([a, ps[0]])
        XCTAssertNotNil(ps[0].streak(id)?.pub?.hubClosedAt[1])
    }
}
