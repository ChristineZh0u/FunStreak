import UIKit
import XCTest
@testable import FunStreak

/// The re-check batch after 29f1a8c: an iCloud account switch, posts that never get lost, personal thumbnails.
final class AccountSwitchTests: XCTestCase {
    typealias PPhone = PublicStreakSyncTests.PPhone
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))

    func testAnotherICloudAccountDoesNotSyncOrWriteTheStreak() async throws {
        let db = InMemoryPublicDB(now: { self.clock.date })
        let a = PPhone("A", db: db, clock: clock)
        let read = a.habit("Read")
        let id = UUID()
        a.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: a.today, firstWeekday: 2),
                                             members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "A", habitID: read.id,
                                                                          joinDay: a.today, isCreator: true, timeZoneID: PPhone.tz.identifier)],
                                             createdDay: a.today)]
        try await a.sync.share(id)
        let before = db.records.mapValues { $0.box.box }

        // The same phone, a different iCloud account signed in.
        let other = PublicStreakSync(store: db.store(for: "_c"), local: a, keys: a.keys, now: { self.clock.date },
                                     timeZone: PPhone.tz, displayName: { "C" },
                                     photos: PhotoFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("acct-\(UUID().uuidString)")))
        let failures = await other.reconcileAll()
        XCTAssertEqual(failures[id] as? PublicSyncError, .otherAccount)
        XCTAssertTrue(other.otherAccountStreaks.contains(id))
        do { try await other.post(id, image: nil, caption: "hello"); XCTFail("must not post under another account") }
        catch { XCTAssertEqual(error as? PublicSyncError, .otherAccount) }
        XCTAssertEqual(db.records.mapValues { $0.box.box }, before, "nothing was written")

        // Signing back in to the right account syncs again.
        let again = await a.sync.reconcileAll()
        XCTAssertTrue(again.isEmpty)
    }
}

@MainActor
final class SavedPostTests: XCTestCase {
    private var root: URL!
    override func setUp() { root = FileManager.default.temporaryDirectory.appendingPathComponent("pp-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func model(habit: Habit) -> AppModel {
        let repo = InMemoryRepository()
        try? repo.save(AppData(habits: [habit], groups: [], results: []))
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let m = AppModel(repository: repo, calculator: StreakCalculator(calendar: c), nightStore: InMemoryNightStore(),
                         screenTime: NoScreenTime(), now: { Date(timeIntervalSince1970: 1_800_000_000) }, backend: nil,
                         publicStore: nil, keyStore: InMemoryKeyStore())
        m.personalStore = PersonalPostStore(root: root)
        return m
    }

    func testAFirstPostWithoutICloudIsKeptOnThisPhone() async throws {
        let h = Habit(name: "Read", emoji: "📖")
        let m = model(habit: h)
        let s = try XCTUnwrap(m.createSharedStreak(habit: h.id, startDay: m.todayKey))
        let r = await m.post(s.id, image: nil, caption: "Kai read a lot")
        XCTAssertEqual(r, .savedOnPhone, "no iCloud: the note is not lost, it is a personal post")
        XCTAssertEqual(m.todayPersonal(h.id)?.caption, "Kai read a lot")
        XCTAssertTrue(m.hasPostToday(h.id), "taking the check-in back still asks first")
    }

    func testAPersonalSaveThatFailsIsNotCalledSaved() async throws {
        let h = Habit(name: "Run", emoji: "🏃")
        let m = model(habit: h)
        // The store's folder is a file, so nothing can be written there.
        FileManager.default.createFile(atPath: root.path, contents: Data())
        let r = await m.postPersonal(habit: h.id, image: nil, caption: "Sam")
        XCTAssertEqual(r, .saveFailed)
        XCTAssertNil(m.todayPersonal(h.id))
    }

    func testThePersonalThumbnailIsSmallAndCached() async throws {
        let h = Habit(name: "Run", emoji: "🏃")
        let m = model(habit: h)
        let big = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).image { ctx in
            UIColor.orange.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
        }.jpegData(compressionQuality: 0.8)!
        let day = m.todayKey
        try m.personalStore.save(habit: h.id, day: day, image: big, caption: nil)
        m.reloadPersonal()
        let post = try XCTUnwrap(m.todayPersonal(h.id))
        let first = await m.personalImage(post, thumb: true)
        let thumb = try XCTUnwrap(first)
        XCTAssertLessThanOrEqual(max(thumb.size.width, thumb.size.height) * thumb.scale, 256)
        let again = await m.personalImage(post, thumb: true)
        XCTAssertTrue(thumb === again, "the second call comes from the cache")
    }

    func testThePollingBacksOff() {
        XCTAssertEqual(SharedStreakDetailView.pollDelays, [30, 120, 300])
    }
}
