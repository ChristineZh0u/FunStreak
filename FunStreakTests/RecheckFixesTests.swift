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
        // Build 159: faster at first, still backing off; Low Power Mode keeps the old slow steps.
        XCTAssertEqual(AppModel.pollDelays, [10, 20, 30, 60, 120])
        XCTAssertEqual(AppModel.lowPowerPollDelays, [30, 120, 300])
    }
}

/// Build 121 on Production: every refresh showed "Could not refresh" with two "Operation Cancelled" queries in the log.
@MainActor
final class RefreshCancelTests: XCTestCase {
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var db: InMemoryPublicDB!
    override func setUp() { db = InMemoryPublicDB(now: { self.now }); DebugErrorLog.reset() }
    override func tearDown() { DebugErrorLog.reset() }

    private func model(_ user: UserID, habit: Habit) -> AppModel {
        let repo = InMemoryRepository()
        try? repo.save(AppData(habits: [habit], groups: [], results: []))
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return AppModel(repository: repo, calculator: StreakCalculator(calendar: c), nightStore: InMemoryNightStore(),
                        screenTime: NoScreenTime(), now: { self.now }, backend: nil,
                        publicStore: db.store(for: user), keyStore: InMemoryKeyStore())
    }

    private func sharedOwner() async throws -> AppModel {
        let h = Habit(name: "Read", emoji: "📖")
        let a = model("_a", habit: h)
        UserDefaults.standard.set("Sam", forKey: "displayName")
        let s = try XCTUnwrap(a.createSharedStreak(habit: h.id, startDay: a.todayKey))
        _ = await a.startInvite(sharedStreak: s.id)
        XCTAssertTrue(a.hasPublicStreaks)
        return a
    }

    func testACancelledCallerDoesNotCancelTheSync() async throws {
        let a = try await sharedOwner()
        db.queryDelay = .milliseconds(150)
        let caller = Task { await a.syncGroups(force: true) }
        try await Task.sleep(for: .milliseconds(30))
        caller.cancel()                                              // the screen went away mid-refresh
        _ = await caller.value
        await a.syncGroups(force: true)                              // joins the running sync
        XCTAssertNil(a.sharingError, "a cancelled caller is not a failure")
        XCTAssertTrue(DebugErrorLog.all.filter { $0.contains("CKError 20") || $0.contains("operationCancelled") || $0.lowercased().contains("cancel") }.isEmpty, "\(DebugErrorLog.all)")
    }

    func testTwoRefreshesAtOnceAreOneSync() async throws {
        let a = try await sharedOwner()
        db.queryDelay = .milliseconds(100)
        async let one: Void = a.refreshFeed()
        async let two: Void = a.refreshFeed()
        _ = await (one, two)
        XCTAssertNil(a.sharingError)
        XCTAssertNotNil(a.feedRefreshedAt)
    }

    func testCancellationIsNeverABanner() {
        XCTAssertTrue(AppModel.isCancellation(CancellationError()))
        XCTAssertTrue(AppModel.isCancellation(BackendError.other("CKError 20")))
        XCTAssertTrue(AppModel.isCancellation(NSError(domain: "CKErrorDomain", code: 20)))
        XCTAssertFalse(AppModel.isCancellation(BackendError.other("CKError 12")))
    }

    func testARealFailureShowsDetailsWithTheCode() async throws {
        let a = try await sharedOwner()
        await a.syncGroups(force: true)                              // the first sync also clears the old record names
        db.failNext = .other("CKError 12")                           // what Production says for a query it does not allow
        await a.syncGroups(force: true)
        XCTAssertNotNil(a.sharingError)
        XCTAssertTrue(a.sharingDetail?.contains("CKError 12") == true, "\(a.sharingDetail ?? "nil")")
        await a.syncGroups(force: true)                              // the next good refresh clears both
        XCTAssertNil(a.sharingError)
        XCTAssertNil(a.sharingDetail)
    }

    func testASubscriptionThatFailsIsLoggedAndDoesNotStopTheSync() async throws {
        db.failSubscribe = .other("CKError 12 subscribe(joinRequest): Invalid arguments")
        let a = try await sharedOwner()                              // share() subscribes; the join-request one fails
        await a.syncGroups(force: true)
        XCTAssertNil(a.sharingError, "a failed push subscription is not a refresh failure")
        XCTAssertTrue(DebugErrorLog.all.contains { $0.contains("subscribe(joinRequest)") }, "\(DebugErrorLog.all)")
        XCTAssertTrue(a.hasPublicStreaks)
    }
}
