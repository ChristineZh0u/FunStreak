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
        // The Shared Streaks section is gone: with nothing waiting there is no banner and no section.
        XCTAssertFalse(app.buttons["needs-you"].exists)
        XCTAssertFalse(app.buttons["shared-empty"].exists)
    }

    func testPlusMakesAHabitWithNoChooser() {
        let app = launch(seed: "one")
        XCTAssertTrue(app.staticTexts["DAY STREAK"].waitForExistence(timeout: 10))
        let plus = app.buttons["New habit"]
        XCTAssertTrue(plus.waitUntilHittable())
        let name = app.textFields["Sleep before 11pm"]
        XCTAssertTrue(plus.tapUntil { name.exists }, "+ did not open the new habit page")
        XCTAssertFalse(app.buttons["With friends"].exists)
    }

    func testABannerShowsWhenASharedStreakNeedsYouAndOpensIt() {
        let app = launch(seed: "needs")
        let banner = app.buttons["needs-you"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        XCTAssertTrue(banner.label.contains("Nobody has joined Read yet"))
        XCTAssertTrue(banner.tapUntil { app.staticTexts["group-streak"].exists || app.buttons["shared-invite"].exists })
    }

    func testTheEmptyTodayExplainsInvitingAndOffersToPasteAnInvite() {
        let app = launch(seed: "empty")
        XCTAssertTrue(app.staticTexts["empty-invite-line"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["empty-paste-invite"].exists || app.buttons["Paste"].exists)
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
        dismissSystemAlerts()
        let app = launch(seed: "one")
        XCTAssertTrue(app.staticTexts["DAY STREAK"].waitForExistence(timeout: 10))
        // Open the habit (tap the card's name area) and plan a one-day break starting today.
        let card = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Exercise'")).firstMatch
        XCTAssertTrue(card.waitUntilHittable())
        let menu = app.buttons["habit-menu"]
        for _ in 0..<4 where !menu.exists {
            card.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3)).tap()
            if menu.waitForExistence(timeout: 6) { break }
        }
        XCTAssertTrue(menu.waitUntilHittable())
        let planItem = app.buttons["Plan a break"].firstMatch
        XCTAssertTrue(menu.tapUntil { planItem.exists })
        let planBar = app.navigationBars["Plan a break"]
        XCTAssertTrue(planItem.tapUntil { planBar.exists })
        XCTAssertTrue(app.staticTexts["All 14 available."].waitForExistence(timeout: 5))
        let planSave = app.buttons["plan-break-save"]
        XCTAssertTrue(planSave.tapUntil { !planBar.exists }, "the plan sheet did not close")

        // It is listed under Upcoming breaks; open it and make it two days.
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'break-'")).firstMatch
        XCTAssertTrue(row.waitUntilHittable())
        XCTAssertTrue(app.staticTexts["1 day"].exists)
        let editSave = app.buttons["edit-break-save"]
        XCTAssertTrue(row.tapUntil { editSave.exists })
        let endPicker = app.datePickers["edit-break-end"]
        XCTAssertTrue(endPicker.waitUntilHittable())
        // The app's day starts at 04:00: before then the break starts on the previous date, and the picker's "today" means
        // that day too (DayClock.picked). So picking the calendar's tomorrow gives 3 days before 04:00 and 2 days after.
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        let expectedLength = Calendar.current.component(.hour, from: Date()) < 4 ? "3 days" : "2 days"
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "MMMM d"
        let day = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", f.string(from: tomorrow))).firstMatch
        let nextMonth = app.buttons["Next Month"].firstMatch
        XCTAssertTrue(endPicker.tapUntil { day.exists || nextMonth.exists }, "the calendar did not open")
        if !day.waitForExistence(timeout: 3) { nextMonth.tap() }                    // tomorrow is next month
        XCTAssertTrue(day.waitUntilHittable())
        day.tap()
        // Close the calendar popover only. Its dismiss region shows up as a button or as a plain element, and a busy
        // simulator can drop the tap, so tap it until no popover is left (a popover left up blocks Save).
        let dismissRegion = app.descendants(matching: .any).matching(identifier: "PopoverDismissRegion").firstMatch
        _ = dismissRegion.waitForExistence(timeout: 3)
        for _ in 0..<4 where dismissRegion.exists {
            dismissRegion.tap()
            if dismissRegion.waitUntilGone(timeout: 5) { break }
        }
        waitGone(dismissRegion)
        // Save once the sheet is settled; tap again only while the sheet is still up.
        let saved = editSave.tapUntil { !editSave.exists }
        if !saved { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\nTREE-DUMP-END") }
        XCTAssertTrue(saved, "the edit sheet did not close")
        let lengthShown = app.staticTexts[expectedLength].waitForExistence(timeout: 10)
        if !lengthShown { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\nTREE-DUMP-END") }
        XCTAssertTrue(lengthShown, "the break is not \(expectedLength)")

        // Cancel it, with the confirmation.
        XCTAssertTrue(row.tapUntil { editSave.exists })
        XCTAssertFalse(app.buttons["Cancel break"].exists, "Cancel break is not a one-tap button")
        XCTAssertTrue(app.buttons["break-more"].tapUntil { app.buttons["Cancel break"].exists }, "the ··· menu has Cancel break")
        let cancel = app.buttons["Cancel break"].firstMatch
        // The confirmation is its own sheet ("Cancel this break?"), shown over the form; its button is the real one.
        let dialogButton = app.sheets["Cancel this break?"].buttons["Cancel break"]
        XCTAssertTrue(cancel.tapUntil { dialogButton.exists })
        XCTAssertTrue(dialogButton.tapUntil { !editSave.exists }, "the break was not cancelled")
        let gone = row.waitUntilGone(timeout: 10)
        if !gone { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\nTREE-DUMP-END") }
        XCTAssertTrue(gone, "the cancelled break is still listed")
    }

    func testLastCardScrollsFullyAboveTheFloatingTabBar() {
        let app = launch(seed: "many")
        XCTAssertTrue(app.staticTexts["DAY STREAK"].waitForExistence(timeout: 10))
        // Scroll to the bottom; the last card (the last habit) must be fully hittable, not hidden behind the floating tab bar.
        let last = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Water'")).firstMatch
        var tries = 0
        while !last.isHittable && tries < 8 { app.swipeUp(); tries += 1 }
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(last.isHittable, "the last card is covered by the floating tab bar")
    }
}
