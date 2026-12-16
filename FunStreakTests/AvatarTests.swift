import XCTest
@testable import FunStreak

/// Profile pictures: the default from the id, saving a choice, and older records without one.
final class AvatarTests: XCTestCase {
    private var defaults: UserDefaults!
    override func setUp() { defaults = UserDefaults(suiteName: "AvatarTests-\(UUID())") }

    func testDefaultIsStableAndInRange() {
        XCTAssertEqual(Avatars.defaultID(for: "_mia"), Avatars.defaultID(for: "_mia"), "the same on every phone and launch")
        let all = Set((0..<500).map { Avatars.defaultID(for: "user-\($0)") })
        XCTAssertTrue(all.allSatisfy { (1...30).contains($0) })
        XCTAssertGreaterThan(all.count, 25, "spread over the pictures")
    }

    func testPickerSavesAndLoads() {
        let first = Avatars.mine(seed: "_me", defaults: defaults)
        XCTAssertEqual(first, Avatars.defaultID(for: "_me"))
        XCTAssertEqual(Avatars.mine(seed: "_other", defaults: defaults), first, "the default is saved once and kept")
        Avatars.choose(12, defaults: defaults)
        XCTAssertEqual(Avatars.mine(seed: "_me", defaults: defaults), 12)
        Avatars.choose(99, defaults: defaults)
        XCTAssertEqual(Avatars.mine(seed: "_me", defaults: defaults), 12, "an invalid choice is ignored")
    }

    func testOldRecordsHaveNoPictureAndNewOnesKeepIt() throws {
        let old = #"{"memberID":"\#(UUID().uuidString)","habitID":"\#(UUID().uuidString)","joinDay":"2026-12-01"}"#
        XCTAssertNil(try JSONDecoder().decode(SharedStreakMember.self, from: Data(old.utf8)).avatar, "older build: initials")
        var m = try JSONDecoder().decode(SharedStreakMember.self, from: Data(old.utf8))
        m.avatar = 7
        XCTAssertEqual(try JSONDecoder().decode(SharedStreakMember.self, from: JSONEncoder().encode(m)).avatar, 7)
        let bad = old.replacingOccurrences(of: "}", with: #","avatar":31}"#)
        XCTAssertNil(try JSONDecoder().decode(SharedStreakMember.self, from: Data(bad.utf8)).avatar, "out of range from another phone")
        XCTAssertNil(Avatars.valid(0)); XCTAssertEqual(Avatars.valid(30), 30)
    }

    func testEveryPictureHasANameAndAnAsset() {
        for id in 1...Avatars.count {
            XCTAssertFalse(Avatars.name(id).isEmpty)
            XCTAssertNotNil(UIImage(named: Avatars.asset(id)), "asset \(Avatars.asset(id))")
        }
    }
}
