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

    func testSavesRowShowsOnToday() {
        let app = launch(seed: "save")
        // The missed-day sheet may appear first (yesterday missed); close it to reach Today.
        let notNow = app.buttons["Not now"]
        if notNow.waitForExistence(timeout: 8) { notNow.tap() }
        // The streak-saves row shows the earned count.
        let saves = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'streak save'")).firstMatch
        XCTAssertTrue(saves.waitForExistence(timeout: 8))
    }

    func testUseASaveFromTheMissedDaySheet() {
        let app = launch(seed: "save")
        // The missed-day sheet appears on open with an ENABLED "Use a streak save (1 left)" button.
        let useSave = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Use a streak save ('")).firstMatch
        XCTAssertTrue(useSave.waitForExistence(timeout: 10))
        XCTAssertTrue(useSave.isEnabled)
        useSave.tap()
        // The sheet closes (the only row was answered) and Today shows 0 saves left.
        let zeroSaves = app.staticTexts.containing(NSPredicate(format: "label CONTAINS '0 streak save'")).firstMatch
        XCTAssertTrue(zeroSaves.waitForExistence(timeout: 8))
        // The missed day is covered, so the 7 day streak is kept.
        let kept = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "7 day streak")).firstMatch
        XCTAssertTrue(kept.waitForExistence(timeout: 5))
    }

    func testPlanEditAndCancelABreak() {
        let app = launch(seed: "one")
        XCTAssertTrue(app.staticTexts["DAY STREAK"].waitForExistence(timeout: 10))
        // Open the habit (tap the card's name area) and plan a one-day break starting today.
        let card = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Exercise'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
        let menu = app.buttons["habit-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        app.buttons["Plan a break"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Plan a break"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["All 14 available."].exists)
        app.navigationBars["Plan a break"].buttons["Save"].tap()

        // It is listed under Upcoming breaks; open it and make it two days.
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'break-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 day"].exists)
        row.tap()
        XCTAssertTrue(app.navigationBars["Edit break"].waitForExistence(timeout: 5))
        app.datePickers["edit-break-end"].tap()
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "MMMM d"
        let day = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", f.string(from: tomorrow))).firstMatch
        if !day.waitForExistence(timeout: 3) { app.buttons["Next Month"].firstMatch.tap() }   // tomorrow is next month
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        let closePopup = app.buttons["PopoverDismissRegion"]                               // close the calendar only
        if closePopup.waitForExistence(timeout: 3) { closePopup.tap() }
        let save = app.navigationBars["Edit break"].buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        if !app.staticTexts["2 days"].waitForExistence(timeout: 5) { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\nTREE-DUMP-END") }
        XCTAssertTrue(app.staticTexts["2 days"].exists)

        // Cancel it, with the confirmation.
        row.tap()
        XCTAssertTrue(app.navigationBars["Edit break"].waitForExistence(timeout: 5))
        app.buttons["Cancel break"].firstMatch.tap()
        // The dialog's own "Cancel break" is the hittable one (the form's button sits behind the dialog).
        // The confirmation is its own sheet ("Cancel this break?"), shown over the form.
        let dialogButton = app.sheets["Cancel this break?"].buttons["Cancel break"]
        XCTAssertTrue(dialogButton.waitForExistence(timeout: 5))
        dialogButton.tap()
        XCTAssertFalse(row.waitForExistence(timeout: 3))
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
