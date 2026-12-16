import XCTest

/// Report and Hide are behind the "···" menu on a Feed card (App Review 1.2: one step away on every post).
final class MoreMenuUITests: XCTestCase {
    func testTheFeedCardHasAMoreMenuWithHide() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "1", "-noCloud", "-uiTestSeed", "feed"]
        app.launch()
        // The first card from Sam (another person); my own cards have no menu.
        let more = app.buttons.matching(identifier: "feed-more").firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 10), "no ··· menu on a card from another person")
        XCTAssertEqual(more.label, "More actions")
        sleep(3)                                   // a sync that failed on the keyless seed would show its banner by now
        XCTAssertFalse(app.staticTexts["Could not refresh. Pull to try again."].exists, "the seed must not show a refresh error")
        XCTAssertTrue(more.tapUntil { app.buttons["Hide Sam"].exists })
        XCTAssertFalse(app.buttons["photo-report"].exists, "no standalone Report button any more")
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/feed-more-menu.png"))
        }
    }
}
