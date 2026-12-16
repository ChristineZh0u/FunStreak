import XCTest
@testable import FunStreak

final class PhotoBlurTests: XCTestCase {
    func testOthersPhotosAreClearByDefault() {
        XCTAssertFalse(PhotoBlur.blurred(mine: false, revealed: false, setting: false), "the switch is off by default")
    }

    func testWithTheSwitchOnOnlyOthersPhotosAreBlurredUntilTapped() {
        XCTAssertTrue(PhotoBlur.blurred(mine: false, revealed: false, setting: true))
        XCTAssertFalse(PhotoBlur.blurred(mine: false, revealed: true, setting: true), "tap to view")
        XCTAssertFalse(PhotoBlur.blurred(mine: true, revealed: false, setting: true), "never my own")
    }

    func testTheStoredDefaultIsOff() {
        let d = UserDefaults(suiteName: "blur-\(UUID().uuidString)")!
        XCTAssertFalse(d.bool(forKey: PhotoBlur.key))
    }
}
