import XCTest

/// Settings has no "Shared streaks" row any more (every group lives under Today > Groups); a join request still lands on Today.
final class SettingsNoSharedListUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/settings-\(name).png"))
        }
    }

    /// No `-selectedTab`: as a launch argument it would pin the tab (taps and the app could not change it).
    private func launch(seed: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-noCloud", "-uiTestSeed", seed] + extra
        app.launch()
        if app.buttons["Not now"].waitForExistence(timeout: 2) { app.buttons["Not now"].tap() }
        return app
    }

    func testSettingsHasNoSharedStreaksRowAndAJoinTapLandsOnTodayGroups() {
        let app = launch(seed: "needs")
        let settings = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settings.tapUntil { app.staticTexts["settings-title"].exists }, "Settings opened")
        for _ in 0..<8 { app.swipeUp() }
        XCTAssertFalse(app.buttons["settings-shared-streaks"].exists, "no Shared streaks row")
        XCTAssertFalse(app.staticTexts["Shared streaks"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'debug report'")).firstMatch.exists,
                      "the debug report is still in Settings")
        shot("no-row")
        // The app was left on Settings. A tap on "Someone wants to join" opens it on Today > Groups (or the group itself).
        app.terminate()
        let again = launch(seed: "needs", extra: ["-simulateJoinTap"])
        let today = again.tabBars.buttons["Today"]
        XCTAssertTrue(today.waitForExistence(timeout: 10))
        let landed = { today.isSelected && (again.staticTexts["group-streak"].exists
                                            || again.segmentedControls["today-mode"].buttons["Groups"].isSelected) }
        let end = Date().addingTimeInterval(10)
        while Date() < end, !landed() { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        shot("join-tap")
        XCTAssertTrue(landed(), "a join request lands on Today > Groups or the group page")
        // The group with no card of its own is still one tap away under "Other groups" (or the banner).
        XCTAssertTrue(again.buttons["needs-you"].exists || again.descendants(matching: .any)["other-group"].exists || again.staticTexts["group-streak"].exists)
    }
}
