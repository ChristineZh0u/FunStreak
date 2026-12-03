import XCTest

/// Drives the real app. In the Simulator Screen Time access always fails, so this covers the failure path.
final class HabitEditorUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud"]
        dismissSystemAlerts()
        app.launch()
    }

    func testEmojiPickerSearchAndPick() throws {
        app.buttons["New habit"].tap()
        XCTAssertTrue(app.textFields["Sleep before 11pm"].waitForExistence(timeout: 10))
        let row = app.buttons["emoji-row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.navigationBars["Choose emoji"].waitForExistence(timeout: 5))
        let search = app.textFields["emoji-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("water")
        let droplet = app.buttons["droplet"].firstMatch
        XCTAssertTrue(droplet.waitForExistence(timeout: 5))
        droplet.tap()
        // Back on the editor, the emoji row now shows the droplet.
        XCTAssertTrue(app.navigationBars["New habit"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'droplet'")).firstMatch.waitForExistence(timeout: 5))
    }

    func testRepeatRowOpensSchedulePickerAndUpdatesSubtitle() throws {
        app.buttons["New habit"].tap()
        let name = app.textFields["Sleep before 11pm"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))

        // The Repeat row is a real tappable control (not static text). Scroll it into view, then tap it.
        let row = app.buttons["repeat-row"].firstMatch
        for _ in 0..<5 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        // The picker page opens (its own screen, titled Repeat).
        let picker = app.navigationBars["Repeat"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        // An inline Picker option renders as a button. Pick "Times a month" (a new period row).
        func option(_ label: String) -> XCUIElement {
            app.buttons[label].firstMatch.exists ? app.buttons[label].firstMatch : app.staticTexts[label].firstMatch
        }
        let monthChoice = option("Times a month")
        XCTAssertTrue(monthChoice.waitForExistence(timeout: 5))
        monthChoice.tap()
        // A stepper appears for the target.
        XCTAssertTrue(app.steppers.firstMatch.waitForExistence(timeout: 5))
        // The new "Times a year" row is also present.
        XCTAssertTrue(option("Times a year").waitForExistence(timeout: 5))

        // Go back; the Repeat row's subtitle now reflects the monthly choice.
        let back = picker.buttons.element(boundBy: 0)
        back.tap()
        XCTAssertTrue(app.navigationBars["New habit"].waitForExistence(timeout: 5))
        let subtitle = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'times a month'")).firstMatch
        XCTAssertTrue(subtitle.waitForExistence(timeout: 5))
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
        // The setup page opens on top of the editor.
        let setupBar = app.navigationBars["Screen Time check"]
        XCTAssertTrue(choose.tapUntil { setupBar.exists }, "the Screen Time page did not open")
        // Try to get access. It fails here, and must say so without closing anything.
        let allow = app.buttons["Allow Screen Time access"]
        XCTAssertTrue(allow.waitUntilHittable(timeout: 10))
        allow.tap()
        // Newer simulators show Apple's real Screen Time prompt. Turn it down (never enter a passcode): that is the failure path.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for _ in 0..<3 {
            let dontAllow = springboard.buttons["Don’t Allow"].exists ? springboard.buttons["Don’t Allow"] : springboard.buttons["Don't Allow"]
            if dontAllow.waitForExistence(timeout: 5) { dontAllow.tap() } else { break }
        }
        let problem = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Screen Time access was not granted'")).firstMatch
        XCTAssertTrue(problem.waitForExistence(timeout: 40))
        XCTAssertTrue(setupBar.exists)
        // Any late system prompt is out of the way before Back (the interruption monitor also handles one).
        springboard.alerts.firstMatch.waitUntilGone(timeout: 5)
        // Back to the editor with the real back button. A busy simulator can drop a tap, so tap until the editor shows.
        let editorBar = app.navigationBars["New habit"]
        let back = app.backButton(in: setupBar)
        let backed = back.tapUntil { editorBar.exists && !setupBar.exists }
        if !backed { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\nTREE-DUMP-END") }
        XCTAssertTrue(backed, "Back did not return to the editor")

        // Back in the editor with what was typed.
        XCTAssertTrue(editorBar.exists)
        XCTAssertEqual(app.textFields["Sleep before 11pm"].value as? String, "Early bird")
        XCTAssertTrue(app.switches["Sleep habit"].exists)
    }
}

/// M2: create a group with a pretend person and see the group screen.
final class GroupScreenUITests: XCTestCase {
    func testCreateGroupAndAllowAJoinRequest() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "1", "-noCloud"]
        app.launch()

        app.buttons["New group"].tap()
        let name = app.textFields["Family"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        let groupName = "UITest \(Int.random(in: 1000...9999))"
        name.typeText(groupName)
        app.buttons["Create"].tap()

        let row = app.staticTexts[groupName]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["Group flame"].waitForExistence(timeout: 10))

        let pretend = app.textFields["Name"]
        for _ in 0..<4 where !pretend.isHittable { app.swipeUp() }
        pretend.tap()
        pretend.typeText("Ana")
        app.buttons["Add a pretend join request"].tap()
        for _ in 0..<4 where !app.buttons["Allow"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Ana wants to join"].waitForExistence(timeout: 5))
        app.buttons["Allow"].tap()
        XCTAssertFalse(app.staticTexts["Ana wants to join"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Ana"].waitForExistence(timeout: 5))
    }
}
