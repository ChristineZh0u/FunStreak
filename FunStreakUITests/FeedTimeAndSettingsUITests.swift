import XCTest

/// The time under a post, the three notification switches and the feedback sheet.
final class FeedTimeAndSettingsUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    func testFeedCardsShowATime() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "1", "-noCloud", "-uiTestSeed", "feed"]
        app.launch()
        XCTAssertTrue(app.staticTexts.matching(identifier: "feed-time").firstMatch.waitForExistence(timeout: 10), "no time under a post")
        shot("feed-times")
    }

    func testSettingsHasThreeSwitchesAndFeedback() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "2", "-noCloud", "-uiTestSeed", "feed"]
        app.launch()
        for id in ["notify-posts-toggle", "notify-likes-toggle", "notify-comments-toggle"] {
            XCTAssertTrue(app.switches[id].waitForExistence(timeout: 10), id)
            XCTAssertEqual(app.switches[id].value as? String, "1", "\(id) is on by default")
        }
        shot("settings-switches")
        let feedback = app.buttons["send-feedback"]
        for _ in 0..<6 where !feedback.exists || !feedback.isHittable { app.swipeUp() }
        XCTAssertTrue(feedback.waitForExistence(timeout: 5))
        feedback.tap()
        XCTAssertTrue(app.textViews["feedback-text"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.switches["feedback-include-info"].value as? String, "0", "off by default")
        shot("settings-feedback")
    }
}
