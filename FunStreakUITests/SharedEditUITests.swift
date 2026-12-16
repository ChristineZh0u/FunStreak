import XCTest

/// docs/SHARED_EDIT_PLAN.md on the debug demo seed: from a shared sleep streak, "Edit my habit" opens my own habit with
/// its sleep times; the days are shown locked with the reason.
final class SharedEditUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    func testEditMyHabitFromASharedSleepStreak() {
        dismissSystemAlerts()
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-todayMode", "groups"]
        app.launch()
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Bed by 11'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        for _ in 0..<4 where !card.isHittable { app.swipeUp() }
        let edit = app.buttons["edit-my-habit"]
        XCTAssertTrue(card.tapUntil { edit.exists }, "the shared streak screen did not open, or has no Edit my habit")
        for _ in 0..<5 where !edit.isHittable { app.swipeUp() }
        shot("shared-edit-my-habit")
        let editorBar = app.navigationBars["Edit habit"]
        XCTAssertTrue(edit.tapUntil { editorBar.exists })
        XCTAssertTrue(app.staticTexts["repeat-locked-note"].waitForExistence(timeout: 5) ||
                      app.staticTexts["Days are shared with friends, so they can't change here."].exists, "the lock reason shows")
        let sleepSwitch = app.switches["Sleep habit"]
        for _ in 0..<4 where !sleepSwitch.exists { app.swipeUp() }
        XCTAssertEqual(sleepSwitch.value as? String, "1", "the shared sleep habit shows its sleep settings")
        XCTAssertTrue(app.staticTexts["Bedtime"].exists || app.datePickers.firstMatch.exists, "bedtime is editable")
        shot("shared-edit-editor")
        let save = editorBar.buttons["Save"]
        XCTAssertTrue(save.tapUntil { !editorBar.exists }, "Save returns to the shared streak")
    }
}
