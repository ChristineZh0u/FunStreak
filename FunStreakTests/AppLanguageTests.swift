import XCTest
@testable import FunStreak

final class AppLanguageTests: XCTestCase {
    private let key = L10n.storageKey
    private var saved: String?

    override func setUp() { saved = UserDefaults.standard.string(forKey: key) }
    override func tearDown() { UserDefaults.standard.set(saved, forKey: key) }

    func testExplicitLanguage() {
        XCTAssertEqual(L10n.string("No habits yet", language: .zhHans), "还没有习惯")
        XCTAssertEqual(L10n.string("No habits yet", language: .en), "No habits yet")
    }

    func testPluralsFollowLanguage() {
        XCTAssertEqual(L10n.string("\(1) people", language: .en), "1 person")
        XCTAssertEqual(L10n.string("\(3) people", language: .en), "3 people")
        XCTAssertEqual(L10n.string("\(3) people", language: .zhHans), "3 人")
    }

    func testStoredSettingDrivesHelperAndModelStrings() {
        UserDefaults.standard.set("zh-Hans", forKey: key)
        XCTAssertEqual(tr("No habits yet"), "还没有习惯")
        XCTAssertEqual(AppData.me.displayName, "我")
        UserDefaults.standard.set("en", forKey: key)
        XCTAssertEqual(tr("No habits yet"), "No habits yet")
        XCTAssertEqual(AppData.me.displayName, "Me")
    }

    func testAppNameInChinese() {
        XCTAssertEqual(L10n.string("Fun Streak 🔥", language: .zhHans), "趣味打卡 🔥")
    }
}
