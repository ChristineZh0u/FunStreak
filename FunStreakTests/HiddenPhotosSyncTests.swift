import XCTest
@testable import FunStreak

/// P9: "Hide photos from this person" follows the iCloud account (key-value storage), with the local list as fallback.
final class HiddenPhotosSyncTests: XCTestCase {
    func testLocalAndICloudListsMergeBothWays() {
        let kvs = InMemoryKeyValueSync()
        kvs.set(["_x"], forKey: HiddenPhotosSync.key)
        let model = AppModel(repository: InMemoryRepository(), backend: nil)
        model.update { $0.hiddenPhotoCreators = ["_y"] }
        model.startHiddenPhotosSync(HiddenPhotosSync(store: kvs))
        XCTAssertEqual(Set(model.data.hiddenPhotoCreators), ["_x", "_y"], "the other phone's list arrives")
        XCTAssertEqual(Set(kvs.array(forKey: HiddenPhotosSync.key) as? [String] ?? []), ["_x", "_y"], "and mine goes up")

        model.hidePhotos(from: "_z")
        XCTAssertTrue((kvs.array(forKey: HiddenPhotosSync.key) as? [String] ?? []).contains("_z"))

        model.mergeHiddenPhotos(["_w"])                       // another phone hid someone (external change)
        XCTAssertTrue(model.data.hiddenPhotoCreators.contains("_w"))
        XCTAssertEqual(model.data.hiddenPhotoCreators.count, 4, "union only, no duplicates")
    }

    func testWithoutICloudTheLocalListStillWorks() {
        let model = AppModel(repository: InMemoryRepository(), backend: nil)
        XCTAssertNil(model.hiddenPhotosSync)
        model.hidePhotos(from: "_z")
        XCTAssertEqual(model.data.hiddenPhotoCreators, ["_z"])
    }

    func testTheMergeKeepsOrderDropsBlanksAndIsCapped() {
        XCTAssertEqual(HiddenPhotosSync.merge(["_a", "", "_b"], ["_b", "_c"]), ["_a", "_b", "_c"])
        XCTAssertEqual(HiddenPhotosSync.merge((0..<600).map { "_\($0)" }, []).count, HiddenPhotosSync.cap)
    }
}
