import XCTest

/// Drives the real app. In the Simulator Screen Time access always fails, so this covers the failure path.
final class HabitEditorUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0"]
        app.launch()
    }

    func testChooseAppsKeepsTheNewHabitPageOpen() throws {
        app.buttons["New habit"].tap()
        let name = app.textFields["Sleep before 11pm"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Early bird")

        let sleepSwitch = app.switches["Sleep habit"]
        XCTAssertTrue(sleepSwitch.waitForExistence(timeout: 5))
        // Tap the switch knob itself; a tap on the row's middle does not flip it.
        let knob = sleepSwitch.switches.firstMatch.exists ? sleepSwitch.switches.firstMatch : sleepSwitch
        knob.tap()
        let on = NSPredicate(format: "value == '1'")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: on, evaluatedWith: sleepSwitch)], timeout: 5), .completed)

        let choose = app.buttons["Choose apps to watch"]
        for _ in 0..<4 where !choose.isHittable { app.swipeUp() }
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.tap()

        // The setup page opens on top of the editor.
        let setupBar = app.navigationBars["Screen Time check"]
        XCTAssertTrue(setupBar.waitForExistence(timeout: 10))
        // Try to get access. It fails here, and must say so without closing anything.
        let allow = app.buttons["Allow Screen Time access"]
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        allow.tap()
        let problem = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Screen Time access was not granted'")).firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 40))
        XCTAssertTrue(setupBar.exists)
        setupBar.buttons.element(boundBy: 0).tap()   // back to the editor

        // Back in the editor with what was typed.
        XCTAssertTrue(app.navigationBars["New habit"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Sleep before 11pm"].value as? String, "Early bird")
        XCTAssertTrue(app.switches["Sleep habit"].exists)
    }
}
