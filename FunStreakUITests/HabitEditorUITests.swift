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
        let problem = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Screen Time access was not granted'")).firstMatch
        // The prompt can come late, and an interruption monitor only runs on the next tap, so poll: turn the prompt
        // down whenever it shows, until the app reports the failure.
        // The prompt can show in SpringBoard or inside the app's own window. If neither a prompt nor the failure shows
        // for a while, the Allow tap was dropped: tap it again.
        // If this simulator already granted access (a past run said yes), Apple's app picker opens instead: that is
        // the other outcome, and the page must stay open just the same. Cancel the picker.
        let picker = app.buttons["ActivityPickerCancelButton"]
        let deadline = Date().addingTimeInterval(75)
        var quietSince = Date()
        while !problem.exists && !picker.exists && Date() < deadline {
            var sawPrompt = false
            for source in [springboard, app!] {
                for label in ["Don’t Allow", "Don't Allow"] where source.buttons[label].exists {
                    source.buttons[label].tap()
                    sawPrompt = true
                }
            }
            if sawPrompt { quietSince = Date() }
            if Date().timeIntervalSince(quietSince) > 15, allow.exists, allow.isHittable {
                allow.tap()
                quietSince = Date()
            }
            _ = problem.waitForExistence(timeout: 1)
        }
        if picker.exists {
            XCTAssertTrue(picker.tapUntil { !picker.exists }, "the app picker did not close")
        } else {
            if !problem.exists { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\n\(springboard.debugDescription)\nTREE-DUMP-END") }
            XCTAssertTrue(problem.exists, "the app did not report the Screen Time failure")
        }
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
        // The form may be scrolled down (smaller screens): off-screen form rows are not in the tree, so scroll back up.
        let nameField = app.textFields["Sleep before 11pm"]
        for _ in 0..<5 where !nameField.exists { app.swipeDown() }
        XCTAssertEqual(nameField.value as? String, "Early bird")
        XCTAssertTrue(app.switches["Sleep habit"].exists)
    }
}

/// Groups are reached from Today now (no Groups tab): create one from the family section, open it from its row.
final class GroupScreenUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "one"]
        dismissSystemAlerts()
        app.launch()
    }

    /// Today → family "+" → New group → Create → back on Today → open it from its family row.
    private func createGroupFromToday() -> String {
        let plus = app.buttons["New group"]
        for _ in 0..<6 where !plus.isHittable { app.swipeUp() }
        let name = app.textFields["Family"]
        XCTAssertTrue(plus.tapUntil { name.exists }, "New group did not open")
        XCTAssertTrue(name.waitUntilHittable())
        name.tap()
        let groupName = "UITest \(Int.random(in: 1000...9999))"
        name.typeText(groupName)
        let row = app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", groupName)).firstMatch
        XCTAssertTrue(app.buttons["Create"].tapUntil { row.exists }, "the new group is not on Today")
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.tapUntil { self.app.staticTexts["Group flame"].exists }, "the group did not open")
        return groupName
    }

    func testCreateGroupAndAllowAJoinRequest() throws {
        _ = createGroupFromToday()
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

    private func row(_ name: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    func testDeleteALocalGroupFromItsScreen() throws {
        let groupName = createGroupFromToday()
        // Alone in a local group: one destructive button, Delete group (no Leave).
        let delete = app.buttons["Delete group"]
        for _ in 0..<6 where !delete.isHittable { app.swipeUp() }
        XCTAssertFalse(app.buttons["Leave group"].exists)
        let dialog = app.alerts["Delete “\(groupName)”?"]
        // No first: nothing happens, the group screen stays.
        XCTAssertTrue(delete.tapUntil { dialog.exists }, "no confirmation")
        XCTAssertTrue(dialog.buttons["No"].tapUntil { !dialog.exists })
        XCTAssertTrue(app.staticTexts["Group flame"].exists, "No must keep the group")
        // Then Yes: it is deleted and we are back on Today.
        XCTAssertTrue(delete.tapUntil { dialog.exists })
        XCTAssertTrue(dialog.buttons["Yes"].tapUntil { !dialog.exists })
        XCTAssertTrue(row(groupName).waitUntilGone(timeout: 10))
        let start = app.buttons["Invite family"]
        for _ in 0..<6 where !start.isHittable { app.swipeUp() }
        XCTAssertTrue(start.waitForExistence(timeout: 5))
    }

    func testSwipeToDeleteAsksFirst() throws {
        let groupName = createGroupFromToday()
        // Back to Today, then the whole list.
        let back = app.navigationBars.buttons["BackButton"].firstMatch
        let seeAll = app.buttons["See all groups"]
        XCTAssertTrue(back.tapUntil { seeAll.exists })
        for _ in 0..<6 where !seeAll.isHittable { app.swipeUp() }
        let listBar = app.navigationBars["Groups"]
        XCTAssertTrue(seeAll.tapUntil { listBar.exists }, "the groups list did not open")
        let cell = app.cells.containing(NSPredicate(format: "label CONTAINS %@", groupName)).firstMatch
        let target = cell.exists ? cell : row(groupName)
        XCTAssertTrue(target.waitUntilHittable())
        let dialog = app.alerts["Delete “\(groupName)”?"]
        func swipeDelete() {
            for _ in 0..<3 where !dialog.exists {
                target.swipeLeft()
                let swipeButton = app.buttons["Delete"].firstMatch
                if swipeButton.waitUntilHittable(timeout: 4) { swipeButton.tap() }
                if dialog.waitForExistence(timeout: 5) { break }
            }
        }
        // The swipe only asks. No keeps the group.
        swipeDelete()
        XCTAssertTrue(dialog.exists, "the swipe did not ask first")
        XCTAssertTrue(dialog.buttons["No"].tapUntil { !dialog.exists })
        XCTAssertTrue(row(groupName).waitForExistence(timeout: 5), "No must keep the group")
        // Swipe again and say Yes: it is gone.
        swipeDelete()
        XCTAssertTrue(dialog.buttons["Yes"].tapUntil { !dialog.exists })
        XCTAssertTrue(row(groupName).waitUntilGone(timeout: 10))
    }
}
