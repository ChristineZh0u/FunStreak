import XCTest

/// The first-launch language choice. `-showLanguageChoice` stands in for a fresh install (the seeds are not fresh installs).
/// No `-appLanguage` here: the choice must change the stored setting, and a launch argument would override it.
final class LanguageUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-selectedTab", "0", "-noCloud", "-uiTestSeed", "empty", "-showLanguageChoice"]
        app.launch()
        return app
    }

    func testAFreshInstallShowsTheChoiceAndChineseSwitchesTheNextScreen() throws {
        let app = launch()
        let zh = app.buttons["language-zh"], en = app.buttons["language-en"]
        XCTAssertTrue(zh.waitForExistence(timeout: 10), "the language choice did not show")
        XCTAssertTrue(en.exists)
        XCTAssertTrue(app.staticTexts["Choose your language\n选择语言"].exists || app.staticTexts.matching(NSPredicate(format: "label CONTAINS '选择语言'")).count > 0)
        XCTAssertTrue(zh.tapUntil { !zh.exists }, "choosing did not continue")
        // The next screen (Today, empty) is in Chinese now.
        XCTAssertTrue(app.tabBars.buttons["今天"].waitForExistence(timeout: 10), "the tab bar is not in Chinese")
        XCTAssertTrue(app.staticTexts["开始你的第一个打卡"].exists || app.staticTexts.matching(NSPredicate(format: "label CONTAINS '打卡'")).count > 0)
    }

    func testEnglishAlsoContinues() throws {
        let app = launch()
        let en = app.buttons["language-en"]
        XCTAssertTrue(en.waitForExistence(timeout: 10))
        XCTAssertTrue(en.tapUntil { !en.exists })
        XCTAssertTrue(app.tabBars.buttons["Today"].waitForExistence(timeout: 10))
    }
}
