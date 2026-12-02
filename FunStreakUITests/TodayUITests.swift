import XCTest

/// The Today screen for 0, 1 and several habits, and the solo (no-group) family state. Seeded deterministically
/// through `-uiTestSeed` so the tests do not depend on the simulator's stored data.
final class TodayUITests: XCTestCase {
    private func launch(seed: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", seed]
        app.launch()
        return app
    }

    func testEmptyStateShowsStartYourFirstStreak() {
        let app = launch(seed: "empty")
        XCTAssertTrue(app.staticTexts["Start your first streak"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Add a Habit"].exists)
    }

    func testOneHabitShowsHeroAndCompletingIncrements() {
        let app = launch(seed: "one")
        // Hero shows the unit label; its number carries an accessibility label "... 4 day streak ...".
        let unit = app.staticTexts["DAY STREAK"]
        XCTAssertTrue(unit.waitForExistence(timeout: 10))
        // The habit card shows the streak as visible text: "🔥 4 day streak" before completing.
        func streakText(_ n: Int) -> XCUIElement {
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "\(n) day streak")).firstMatch
        }
        XCTAssertTrue(streakText(4).waitForExistence(timeout: 5))
        // The card offers Complete; tapping it keeps the streak and increments it to 5.
        let complete = app.buttons["Complete"].firstMatch
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        complete.tap()
        XCTAssertTrue(streakText(5).waitForExistence(timeout: 5))
        // Solo user: the Invite family card is shown (no fake family, no leaderboard).
        for _ in 0..<4 where !app.buttons["Invite family"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["Invite family"].waitForExistence(timeout: 5))
    }

    func testManyHabitsHeroPicksLongest() {
        let app = launch(seed: "many")
        // Exercise has the longest streak (9 into today); it is the hero habit named under the number.
        XCTAssertTrue(app.staticTexts["DAY STREAK"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "9 day streak")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Exercise"].firstMatch.waitForExistence(timeout: 5))
        // Several cards are present.
        XCTAssertTrue(app.staticTexts["Read"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Water"].firstMatch.waitForExistence(timeout: 5))
    }

    func testLastCardScrollsFullyAboveTheFloatingTabBar() {
        let app = launch(seed: "many")
        XCTAssertTrue(app.staticTexts["DAY STREAK"].waitForExistence(timeout: 10))
        // Scroll to the bottom; the last card (solo user -> Invite family) must be fully hittable, not hidden
        // behind the floating tab bar.
        let last = app.buttons["Invite family"]
        var tries = 0
        while !last.isHittable && tries < 8 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(last.isHittable, "the last card is covered by the floating tab bar")
    }
}
