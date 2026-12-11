import XCTest

/// Bug: "Sleep" missing when editing an old habit. The editor shows it for an existing habit too, and it turns on.
final class EditHabitSleepUITests: XCTestCase {
    func testEditingAnExistingHabitShowsTheSleepSwitch() {
        dismissSystemAlerts()
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "one"]
        app.launch()
        XCTAssertTrue(app.staticTexts["DAY STREAK"].waitForExistence(timeout: 10))
        let card = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Exercise'")).firstMatch
        XCTAssertTrue(card.waitUntilHittable())
        let menu = app.buttons["habit-menu"]
        for _ in 0..<4 where !menu.exists {
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
            if menu.waitForExistence(timeout: 6) { break }
        }
        XCTAssertTrue(menu.waitUntilHittable())
        let edit = app.buttons["Edit"].firstMatch
        XCTAssertTrue(menu.tapUntil { edit.exists })
        let editorBar = app.navigationBars["Edit habit"]
        XCTAssertTrue(edit.tapUntil { editorBar.exists })
        let sleepSwitch = app.switches["Sleep habit"]
        for _ in 0..<4 where !sleepSwitch.exists { app.swipeUp() }
        XCTAssertTrue(sleepSwitch.waitForExistence(timeout: 5), "no Sleep switch when editing an existing habit")
        let knob = sleepSwitch.switches.firstMatch.exists ? sleepSwitch.switches.firstMatch : sleepSwitch
        knob.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: sleepSwitch)], timeout: 5),
                       .completed)
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5) || app.staticTexts["Bedtime"].exists, "bedtime shows")
        // Build 137 bug: Save must close the editor even without Screen Time access or chosen apps (the simulator has none).
        let save = app.navigationBars["Edit habit"].buttons["Save"]
        XCTAssertTrue(save.tapUntil { !editorBar.exists }, "Save did not close the editor of a sleep habit")
    }
}
