import XCTest
@testable import FunStreak

/// P9 / code review #19: hidden people follow the Apple ID (iCloud key-value storage); the newest change wins, so
/// Unhide works too. Without iCloud the local list still works.
final class HiddenPhotosSyncTests: XCTestCase {
    func model(_ now: @escaping () -> Date = Date.init) -> AppModel {
        AppModel(repository: InMemoryRepository(), now: now, backend: nil)
    }

    func testTheNewerListWinsBothWays() {
        let kvs = InMemoryKeyValueSync()
        kvs.set(HiddenPeople(users: ["_x": "Sam"], at: Date(timeIntervalSince1970: 2_000)).plist, forKey: HiddenPeople.key)
        let m = model { Date(timeIntervalSince1970: 3_000) }
        m.startHiddenPhotosSync(HiddenPhotosSync(store: kvs))
        XCTAssertEqual(m.data.hiddenPhotoCreators, ["_x"], "the other phone's newer list arrives")
        XCTAssertEqual(m.data.hiddenPhotoNames["_x"], "Sam")

        m.hidePhotos(from: "_z", name: "Kai")
        XCTAssertEqual(Set(HiddenPeople(plist: kvs.dictionary(forKey: HiddenPeople.key))?.users.keys ?? [:].keys), ["_x", "_z"])

        m.setHidden("_x", name: "Sam", hidden: false)          // Unhide, and it stays unhidden in iCloud
        XCTAssertEqual(m.data.hiddenPhotoCreators, ["_z"])
        XCTAssertEqual(HiddenPeople(plist: kvs.dictionary(forKey: HiddenPeople.key))?.users.keys.sorted(), ["_z"])

        m.receiveHiddenPeople(HiddenPeople(users: ["_old": ""], at: Date(timeIntervalSince1970: 1_000)))
        XCTAssertEqual(m.data.hiddenPhotoCreators, ["_z"], "an older list never wins")
    }

    func testWithoutICloudTheLocalListStillWorks() {
        let m = model()
        XCTAssertNil(m.hiddenPhotosSync)
        m.hidePhotos(from: "_z", name: "Kai")
        XCTAssertEqual(m.data.hiddenPhotoCreators, ["_z"])
        m.setHidden("_z", name: "Kai", hidden: false)
        XCTAssertTrue(m.data.hiddenPhotoCreators.isEmpty)
    }

    func testABadICloudValueIsIgnored() {
        XCTAssertNil(HiddenPeople(plist: ["users": 3]))
        XCTAssertEqual(HiddenPeople(users: ["": "x", "_a": "A"], at: .distantPast).users.keys.sorted(), ["_a"])
    }
}
