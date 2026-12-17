import XCTest

/// Walks the join flow on the Debug join demo (fake owner Sam, in-memory store): a new person asks to join; the join push is
/// refused; a failed join shows its error inside the sheet; Send report opens the report with Copy and Share.
final class JoinWalkUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }
    /// The simulator's "Apple Account Verification" alert sits over the app; close it from SpringBoard.
    private func closeAppleAlert() {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let b = sb.alerts.buttons["Not Now"]
        if b.waitForExistence(timeout: 6) { b.tap() }
    }
    private func launch(_ mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "empty", "-joinDemo", mode]
        app.launch()
        closeAppleAlert()
        return app
    }

    func testNewPersonJoinsEvenWhenThePushIsRefused() {
        dismissSystemAlerts()
        let app = launch("push")
        let name = app.textFields["name-field"]
        XCTAssertTrue(name.waitForExistence(timeout: 20), "the join sheet with the name step")
        shot("1-join-name-avatar")
        name.tap(); name.typeText("Mia\n")
        let ask = app.buttons["public-join"]
        XCTAssertTrue(ask.waitUntilHittable())
        ask.tap()
        XCTAssertTrue(app.textFields["name-field"].waitUntilGone(timeout: 20), "the sheet closed: the join went through")
        XCTAssertFalse(app.staticTexts["join-error"].exists)
        shot("2-join-sent-push-refused")
    }

    func testFailedJoinShowsErrorInsideSheetThenReportThenRetry() {
        dismissSystemAlerts()
        let app = launch("fail")
        let name = app.textFields["name-field"]
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        name.tap(); name.typeText("Mia\n")
        app.buttons["public-join"].tap()
        let err = app.staticTexts["join-error"]
        XCTAssertTrue(err.waitForExistence(timeout: 15), "the error shows inside the sheet")
        shot("3-join-error-in-sheet")
        XCTAssertTrue(app.buttons["Try again"].exists)
        let report = app.buttons["join-send-report"]
        XCTAssertTrue(report.waitUntilHittable())
        report.tap()
        XCTAssertTrue(app.buttons["debug-report-copy"].waitForExistence(timeout: 10))
        // Copy and Share sit above the report text, so both show without scrolling. The scroll is only a fallback.
        let share = app.buttons["debug-report-share"]
        XCTAssertTrue(share.waitForExistence(timeout: 5) && share.isHittable, "Share shows without scrolling")
        for _ in 0..<4 where !share.exists { app.swipeUp() }
        if !share.exists { print("JOINTREE\n" + app.debugDescription.prefix(4000)) }
        XCTAssertTrue(share.exists, "Share is always there (the no-Mail fallback)")
        shot("4-report-copy-share-no-mail")
        app.buttons["debug-report-copy"].tap()
        XCTAssertTrue(app.buttons["debug-report-copy"].exists, "Copy does not close the report")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Try again"].waitUntilHittable(), "back in the join sheet")
        app.buttons["Try again"].tap()
        let joined = app.staticTexts["Waiting for Sam to say yes."].waitForExistence(timeout: 20)
        shot("5-retry-joined")
        XCTAssertTrue(joined, "the retry works")
    }

    /// "A new habit" is chosen when the sheet opens, also when the person already has a matching habit; they can switch.
    func testNewHabitIsChosenByDefaultEvenWithExistingHabits() {
        dismissSystemAlerts()
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "one", "-joinDemo", "ok"]
        app.launch()
        closeAppleAlert()
        let newHabit = app.buttons["join-new-habit"]
        XCTAssertTrue(newHabit.waitForExistence(timeout: 20), "the join sheet")
        let existing = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Exercise'")).firstMatch
        XCTAssertTrue(existing.exists, "the person's own daily habit is offered")
        XCTAssertTrue(newHabit.isSelected, "A new habit is the default")
        XCTAssertFalse(existing.isSelected)
        shot("6-join-default-new-habit")
        existing.tap()
        XCTAssertTrue(existing.isSelected, "switching to an existing habit works")
        XCTAssertFalse(newHabit.isSelected)
    }

    /// A habit with another schedule (weekly Gym for a daily group) is shown, not pickable, with the reason.
    func testAHabitWithAnotherScheduleIsShownAsNotPickable() {
        dismissSystemAlerts()
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "campfire", "-joinDemo", "ok"]
        app.launch()
        closeAppleAlert()
        XCTAssertTrue(app.buttons["join-new-habit"].waitForExistence(timeout: 20), "the join sheet")
        let blocked = app.descendants(matching: .any)["join-incompatible"].firstMatch
        for _ in 0..<3 where !blocked.exists { app.swipeUp() }
        XCTAssertTrue(blocked.waitForExistence(timeout: 5), "the weekly habit is listed as not pickable")
        XCTAssertTrue(blocked.label.contains("different schedule"))
        XCTAssertTrue(app.buttons["join-new-habit"].isSelected, "A new habit stays the default")
        shot("join-blocked-schedule")
    }
}
