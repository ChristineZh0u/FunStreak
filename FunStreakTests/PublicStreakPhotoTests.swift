import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FunStreak

/// P9: photo proof (docs/PUBLIC_DB_PLAN.md 14.0). Placeholder people A (owner), B, C, D on the fake public DB.
final class PublicStreakPhotoTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.clock.date }) }

    func converge(_ phones: [PPhone], rounds: Int = 4) async {
        for _ in 0..<rounds { for p in phones { for (id, e) in await p.sync.reconcileAll() { XCTFail("\(p.user) \(id): \(e)") } } }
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

    // MARK: Fixtures

    /// A JPEG or HEIC with GPS, EXIF, TIFF and IPTC blocks carrying marker text, and orientation 6 (rotated).
    static func photo(width: Int = 4000, height: Int = 3000, type: UTType = .jpeg) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<40 {
            ctx.setFillColor(CGColor(red: CGFloat(i % 7) / 7, green: CGFloat(i % 5) / 5, blue: CGFloat(i % 3) / 3, alpha: 1))
            ctx.fill(CGRect(x: i * width / 40, y: (i * 37) % height, width: width / 40 + 3, height: height / 3))
        }
        let image = ctx.makeImage()!
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 47.6062, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 122.3321, kCGImagePropertyGPSLongitudeRef: "W"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "SECRET-EXIF-MARKER",
                                             kCGImagePropertyExifLensModel: "SECRET-LENS-MARKER"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SECRET-MAKE-MARKER", kCGImagePropertyTIFFModel: "SECRET-MODEL"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCaptionAbstract: "SECRET-IPTC-MARKER"],
        ]
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    static func properties(_ data: Data) -> [String: Any] {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] ?? [:]
    }

    static func isImage(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetType(src) != nil && CGImageSourceGetCount(src) > 0
    }

    // MARK: PhotoPrep

    func testPrepStripsEveryMetadataBlockAndKeepsTheOrientation() throws {
        let sources = [Self.photo()] + (PhotoPrep.canEncode(.heic) ? [Self.photo(type: .heic)] : [])
        for (n, src) in sources.enumerated() {
            XCTAssertNotNil(Self.properties(src)[kCGImagePropertyGPSDictionary as String], "the fixture has GPS (\(n))")
            for allowHEIC in [true, false] {
                let out = try PhotoPrep.prepare(src, allowHEIC: allowHEIC)
                XCTAssertLessThanOrEqual(out.photo.count, PhotoPrep.maxBytes)
                for data in [out.photo, out.thumb] {
                    let p = Self.properties(data)
                    XCTAssertNil(p[kCGImagePropertyGPSDictionary as String], "no GPS")
                    XCTAssertNil(p[kCGImagePropertyIPTCDictionary as String], "no IPTC")
                    XCTAssertNil(p[kCGImagePropertyMakerAppleDictionary as String], "no maker data")
                    XCTAssertNil((p[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFMake as String])
                    for marker in ["SECRET-EXIF-MARKER", "SECRET-LENS-MARKER", "SECRET-MAKE-MARKER", "SECRET-IPTC-MARKER"] {
                        XCTAssertNil(data.range(of: Data(marker.utf8)), "\(marker) is gone")
                    }
                    XCTAssertEqual(p[kCGImagePropertyOrientation as String] as? Int ?? 1, 1, "pixels are already turned")
                    let w = p[kCGImagePropertyPixelWidth as String] as? Int ?? 0, h = p[kCGImagePropertyPixelHeight as String] as? Int ?? 0
                    XCTAssertLessThan(w, h, "orientation 6 applied: the 4000x3000 source is now portrait")
                }
                let tw = Self.properties(out.thumb)[kCGImagePropertyPixelHeight as String] as? Int ?? 0
                XCTAssertLessThanOrEqual(tw, PhotoPrep.thumbPixels)
                XCTAssertEqual(CGImageSourceGetType(CGImageSourceCreateWithData(out.photo as CFData, nil)!) as String?,
                               allowHEIC && PhotoPrep.canEncode(.heic) ? UTType.heic.identifier : UTType.jpeg.identifier)
            }
        }
    }

    func testPrepRefusesSomethingThatIsNotAnImage() {
        XCTAssertThrowsError(try PhotoPrep.prepare(Data("not a photo".utf8))) { XCTAssertEqual($0 as? PhotoPrep.PrepError, .notAnImage) }
    }

    // MARK: Sync

    func testAPhotoReachesTheOthersByNameAndOpensFull() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b])
        let photo = try XCTUnwrap(a.streak(id)?.photos.first)
        XCTAssertEqual(photo.userID, "_b")
        XCTAssertTrue(photo.name.hasPrefix("p-"))
        XCTAssertTrue(Self.isImage(try XCTUnwrap(a.sync.thumb(id, photo))))
        let full = try await a.sync.fullPhoto(id, photo)
        XCTAssertTrue(Self.isImage(full))
        let record = try XCTUnwrap(db.records[photo.name]?.box)
        XCTAssertFalse(Self.isImage(try XCTUnwrap(record.photoData)), "the server holds only sealed bytes")
        XCTAssertLessThanOrEqual(record.photoData?.count ?? .max, Box.maxPhotoSealed)
        XCTAssertFalse(db.records.values.contains { $0.box.box.range(of: a.sync.thumb(id, photo)!) != nil }, "no plain thumb anywhere")
        for f in b.sync.photos.allFiles() + a.sync.photos.allFiles() {
            XCTAssertFalse(Self.isImage(try Data(contentsOf: f)), "no plain image on disk: \(f.lastPathComponent)")
        }
    }

    func testOnePhotoADayAndChangeReplacesIt() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.addPhoto(id, image: Self.photo())
        try await b.sync.addPhoto(id, image: Self.photo(width: 3000, height: 2000))
        await converge([a, b])
        XCTAssertEqual(db.records.values.filter { $0.box.creator == "_b" && $0.box.recordName.hasPrefix("p-") }.count, 1)
        XCTAssertEqual(a.streak(id)?.photos.count, 1)
        XCTAssertEqual(b.streak(id)?.pub?.myPhotos.count, 1)
    }

    func testASquattedNameMovesToNameDash1AndAForgedListingIsIgnored() async throws {
        let (a, ps, id) = try await group(["B", "C"])
        let (b, c) = (ps[0], ps[1])
        let k = try c.sync.streakKey(id, generation: 1)
        let squatted = k.photoName(user: "_b", day: c.today)
        try await c.sync.store.savePhoto(recordName: squatted, tag: k.photoTag, box: Data(count: 64), photoData: Data(count: 64))
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b, c])
        XCTAssertEqual(b.streak(id)?.pub?.myPhotos.first?.name, squatted + "-1")
        XCTAssertEqual(a.streak(id)?.photos.filter { $0.userID == "_b" }.map(\.name), [squatted + "-1"])

        // B's listing names a record C made: the creator does not match, so it never shows as B's.
        try await c.sync.addPhoto(id, image: Self.photo())
        let cName = try XCTUnwrap(c.streak(id)?.pub?.myPhotos.first?.name)
        b.data.sharedStreaks[0].pub?.myPhotos.append(PhotoRef(day: b.today.adding(-1), name: cName, gen: 1))
        await converge([a, b, c])
        XCTAssertFalse(a.streak(id)?.photos.contains { $0.userID == "_b" && $0.name == cName } ?? true)
        XCTAssertTrue(a.streak(id)?.photos.contains { $0.userID == "_c" && $0.name == cName } ?? false)
    }

    func testAMovedOrTamperedOrOversizedPhotoIsRefused() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b])
        let photo = try XCTUnwrap(a.streak(id)?.photos.first)
        let box = try XCTUnwrap(db.records[photo.name]?.box.box)
        XCTAssertNil(a.sync.openPhotoBox(id, box: box, name: "p-elsewhere", gen: 1), "moved to another record name")
        XCTAssertNil(a.sync.openPhotoBox(UUID(), box: box, name: photo.name, gen: 1), "another streak")
        XCTAssertNil(a.sync.openPhotoBox(id, box: box, name: photo.name, gen: 2), "wrong key generation")
        var cut = box; cut.removeLast(10)
        XCTAssertNil(a.sync.openPhotoBox(id, box: cut, name: photo.name, gen: 1), "truncated")
        // B overwrites its record with a 400 KB blob: readers refuse it.
        try await b.sync.store.savePhoto(recordName: photo.name, tag: "t", box: box, photoData: Data(count: 400_000))
        a.sync.photos.uncache(photo.name)
        a.sync.photos.cache(box, name: photo.name, full: false)
        do { _ = try await a.sync.fullPhoto(id, photo); XCTFail("an oversized photo opened") }
        catch { XCTAssertEqual(error as? PublicSyncError, .photoGone) }
    }

    func testPhotosDoNotExpire() async throws {
        XCTAssertNil(PublicStreakSync.photoRetention, "product decision: photos are kept")
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b])
        XCTAssertEqual(a.streak(id)?.photos.count, 1)
        clock.advance(days: 400)
        await converge([a, b])
        XCTAssertTrue(db.records.keys.contains { $0.hasPrefix("p-") }, "the record is still on the server after 400 days")
        XCTAssertEqual(b.streak(id)?.pub?.myPhotos.count, 1, "and still listed by its writer")
        XCTAssertEqual(a.streak(id)?.photos.count, 0, "a reader loads only the newest days (older ones stay on the server)")
    }

    func testTakingACheckInBackDeletesItsPhotoRecord() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b])
        let name = try XCTUnwrap(b.streak(id)?.pub?.myPhotos.first?.name)
        XCTAssertNotNil(db.records[name])
        await b.sync.removePhoto(id, day: b.today)
        XCTAssertNil(db.records[name], "deleted on the server")
        XCTAssertTrue(b.streak(id)?.pub?.myPhotos.isEmpty ?? false)
        await converge([a, b])
        XCTAssertEqual(a.streak(id)?.photos.count, 0, "gone for the others")
    }

    func testEndingTheGroupDeletesTheOwnersPhotosAtOnce() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await a.sync.addPhoto(id, image: Self.photo())
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b])
        XCTAssertEqual(db.records.keys.filter { $0.hasPrefix("p-") }.count, 2)
        try await a.sync.end(id)
        XCTAssertEqual(db.records.values.filter { $0.box.creator == "_a" && $0.box.recordName.hasPrefix("p-") }.count, 0, "owner's photo went")
        await converge([a, b])
        XCTAssertEqual(db.records.keys.filter { $0.hasPrefix("p-") }.count, 0, "the member's photo went when B read the end hub")
    }

    func testAKeyChangeKeepsOldPhotosAndANewPhoneGetsTheOldKeyBack() async throws {
        let (a, ps, id) = try await group(["B", "C", "D"])
        let (b, c, d) = (ps[0], ps[1], ps[2])
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b, c, d])
        let old = try XCTUnwrap(d.streak(id)?.photos.first)
        try await a.sync.remove(id, user: "_c")
        await converge([a, b, c, d])
        XCTAssertEqual(d.streak(id)?.pub?.generation, 2)
        XCTAssertNotNil(d.sync.thumb(id, old), "a photo from before the key change still opens")

        // D on a new phone: the old key is gone from this phone; the hub's key chain brings it back.
        d.keys.delete(KeyAccount.streakKey(id, generation: 1))
        XCTAssertNil(d.sync.thumb(id, old))
        await converge([d])
        XCTAssertNotNil(d.keys.get(KeyAccount.streakKey(id, generation: 1)))
        XCTAssertNotNil(d.sync.thumb(id, old))

        // A photo after the removal is closed to C, who only ever had the old key.
        clock.advance(days: 1)
        try await b.sync.addPhoto(id, image: Self.photo())
        let newName = try XCTUnwrap(b.streak(id)?.pub?.myPhotos.first { $0.gen == 2 }?.name)
        let newBox = try XCTUnwrap(db.records[newName]?.box.box)
        let k1 = try a.sync.streakKey(id, generation: 1)
        let outer: PublicEnvelope = try XCTUnwrap(SharedCodec.decode(newBox))
        XCTAssertThrowsError(try Box.open(outer.body, key: k1.encKey, context: b.sync.photoContext(k1, name: newName, full: false)))
        XCTAssertEqual(c.streak(id)?.pub?.joinState, .removed)
    }

    func testLeavingDeletesMyPhotosFirstAndAnOfflineDeleteIsRetried() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b])
        let name = try XCTUnwrap(b.streak(id)?.pub?.myPhotos.first?.name)
        db.failNext = .rateLimited
        await b.sync.cleanUpMine(id, keepCopy: true)
        XCTAssertEqual(b.data.recordDeletes, [name], "queued while offline")
        XCTAssertNotNil(db.records[name])
        _ = await b.sync.reconcileAll()
        XCTAssertNil(db.records[name], "deleted on the next sync")
        XCTAssertTrue(b.data.recordDeletes.isEmpty)
    }

    func testAFailedUploadStaysPendingSealedAndGoesOutLater() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        db.failNext = .rateLimited
        do { try await b.sync.addPhoto(id, image: Self.photo()); XCTFail("should fail") } catch {}
        XCTAssertEqual(b.sync.photos.pending(id).count, 1)
        for f in b.sync.photos.allFiles() { XCTAssertFalse(Self.isImage(try Data(contentsOf: f)), "pending is sealed") }
        await converge([b, a])
        XCTAssertTrue(b.sync.photos.pending(id).isEmpty)
        XCTAssertEqual(a.streak(id)?.photos.count, 1)
    }

    func testHiddenPeoplesPhotosAreNotShownOrFetched() async throws {
        let (a, ps, id) = try await group(["B"])
        let b = ps[0]
        a.data.hiddenPhotoCreators = ["_b"]
        try await b.sync.addPhoto(id, image: Self.photo())
        await converge([a, b])
        XCTAssertTrue(a.streak(id)?.photos.isEmpty ?? false)
        XCTAssertTrue(a.sync.visiblePhotos(id).isEmpty)
        XCTAssertEqual(b.sync.visiblePhotos(id).count, 1, "B still sees its own")
    }

    func testTheReportNamesTheRecordAndCarriesNoKey() async throws {
        let (a, ps, id) = try await group(["B"])
        try await ps[0].sync.addPhoto(id, image: Self.photo())
        await converge([a, ps[0]])
        let photo = try XCTUnwrap(a.streak(id)?.photos.first)
        let k = try a.sync.streakKey(id, generation: 1)
        let body = AppModel.reportBody(photo: photo, tag: k.photoTag, reason: "Something else", version: "1.0 (70)")
        XCTAssertTrue(body.contains(photo.name))
        XCTAssertTrue(body.contains(k.photoTag))
        XCTAssertFalse(body.contains("_b"), "the creator ID is hashed")
        for secret in [k.raw.base64EncodedString(), JoinLink.b64url(k.raw), k.raw.map { String(format: "%02x", $0) }.joined()] {
            XCTAssertFalse(body.contains(secret))
        }
    }

    func testAnOlderPublicShareInTheFileStillLoads() throws {
        // A copy written before hubNames, key change and photo fields existed.
        let old = #"{"myUserID":"_a","ownerUserID":"_a","ownerSigningKey":"AAAA","joinTag":"t","joinState":"joined","myRecordName":"r"}"#
        let pub = try XCTUnwrap(SharedCodec.decode(Data(old.utf8)) as PublicShare?)
        XCTAssertEqual(pub.generation, 1)
        XCTAssertTrue(pub.myPhotos.isEmpty)
        XCTAssertTrue(pub.hubNames.isEmpty)
    }
}
