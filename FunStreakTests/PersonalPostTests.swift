import XCTest
@testable import FunStreak

final class PersonalPostTests: XCTestCase {
    private var root: URL!
    private let habit = UUID()
    private let day = LocalDay(year: 2026, month: 12, day: 3)

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pp-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testSaveReadAndDelete() throws {
        let store = PersonalPostStore(root: root)
        try store.save(habit: habit, day: day, image: Data([1, 2, 3]), caption: "Sam's run")
        XCTAssertEqual(store.post(habit: habit, day: day)?.caption, "Sam's run")
        XCTAssertEqual(store.imageData(habit: habit, day: day), Data([1, 2, 3]))
        XCTAssertEqual(store.all().count, 1)
        store.delete(habit: habit, day: day)
        XCTAssertNil(store.post(habit: habit, day: day))
        XCTAssertNil(store.imageData(habit: habit, day: day))
    }

    func testNoteOnlyAndEmptySave() throws {
        let store = PersonalPostStore(root: root)
        try store.save(habit: habit, day: day, image: nil, caption: "Kai")
        XCTAssertEqual(store.post(habit: habit, day: day)?.hasImage, false)
        try store.save(habit: habit, day: day, image: nil, caption: nil)     // nothing to keep removes it
        XCTAssertNil(store.post(habit: habit, day: day))
    }

    func testDeleteAllForHabitKeepsOthers() throws {
        let store = PersonalPostStore(root: root)
        let other = UUID()
        try store.save(habit: habit, day: day, image: nil, caption: "a")
        try store.save(habit: other, day: day, image: nil, caption: "b")
        store.deleteAll(habit: habit)
        XCTAssertEqual(store.all().map(\.habitID), [other])
    }

    func testRootIsExcludedFromBackup() throws {
        let store = PersonalPostStore(root: root)
        try store.save(habit: habit, day: day, image: nil, caption: "a")
        XCTAssertEqual(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }

    func testMagicMilestones() {
        for n in [7, 30, 100, 365, 730, 1095] { XCTAssertTrue(isMagicMilestone(n), "\(n)") }
        for n in [0, 1, 8, 29, 31, 99, 364, 366] { XCTAssertFalse(isMagicMilestone(n), "\(n)") }
    }
}

final class HeroFireTests: XCTestCase {
    func testACheckInTodayIsNeverADeadOrEmptyFire() {
        for value in [1, 7, 24, 30, 365] {
            for done in [true, false] {
                let m = HeroScene.fireMode(hasHero: true, lit: true, heroDone: done, value: value)
                XCTAssertTrue(m == .live || m == .magic, "streak \(value) checked in must burn")
            }
        }
        XCTAssertEqual(HeroScene.fireMode(hasHero: false, lit: false, heroDone: false, value: 0), .empty)
        XCTAssertEqual(HeroScene.fireMode(hasHero: true, lit: false, heroDone: false, value: 24), .smolder)
        XCTAssertEqual(HeroScene.fireMode(hasHero: true, lit: true, heroDone: true, value: 30), .magic)
    }

    func testTheMagicToastComesOncePerMilestoneEver() {
        let d = UserDefaults(suiteName: "magic-\(UUID().uuidString)")!
        let habit = UUID()
        XCTAssertTrue(MagicCelebrations.claim(habit: habit, unit: "day", value: 7, defaults: d))
        XCTAssertFalse(MagicCelebrations.claim(habit: habit, unit: "day", value: 7, defaults: d), "undo then redo")
        XCTAssertTrue(MagicCelebrations.claim(habit: habit, unit: "day", value: 30, defaults: d))
        XCTAssertTrue(MagicCelebrations.claim(habit: UUID(), unit: "day", value: 7, defaults: d), "another habit")
        XCTAssertTrue(MagicCelebrations.claim(habit: habit, unit: "week", value: 7, defaults: d), "weeks are their own milestone")
    }
}
