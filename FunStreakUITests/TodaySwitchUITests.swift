import XCTest

/// Option 3 on the debug demo seed: Today's Personal | Groups switch, and a group page with Nudge.
final class TodaySwitchUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    /// Screenshots of the weekly demo group ("Workout Crew"): the Groups list with 3 groups, and its page.
    func testWeeklyGroupScreenshots() {
        dismissSystemAlerts()
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-todayMode", "groups"]
        app.launch()
        let weekly = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Workout Crew'")).firstMatch
        // A "Did you forget to tap in?" sheet can open first (a demo week that just turned over): close it.
        let notNow = app.buttons["Not now"]
        if notNow.waitForExistence(timeout: 4) { notNow.tap() }
        XCTAssertTrue(app.staticTexts["My Groups"].waitForExistence(timeout: 10))
        shot("groups-list-top")
        for _ in 0..<6 where !weekly.isHittable { app.swipeUp() }
        XCTAssertTrue(weekly.waitForExistence(timeout: 5))
        shot("groups-list-bottom")
        XCTAssertTrue(weekly.tapUntil { app.staticTexts["group-streak"].exists }, "the weekly group did not open")
        shot("weekly-group-top")
        app.swipeUp()
        shot("weekly-group-people")
    }

    /// The fire tells the story: lit after "Going to bed"; after the phone check says "over", the next open plays the dying fire
    /// once and the card says why.
    func testTheFireIsLitThenDiesWithAReason() {
        dismissSystemAlerts()
        for mode in ["lit", "dying"] {
            let app = XCUIApplication()
            app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-todayMode", "groups", "-fireDemo", mode]
            app.launch()
            XCTAssertTrue(app.staticTexts["My Groups"].waitForExistence(timeout: 10))
            shot(mode == "lit" ? "fire-lit" : "fire-dying-playing")
            let state = app.staticTexts.matching(identifier: "group-card-state").firstMatch   // one sleep habit, two group cards
            for _ in 0..<5 where !state.exists || !state.isHittable { app.swipeUp() }
            XCTAssertTrue(state.waitForExistence(timeout: 5), "no state line on the sleep card")
            XCTAssertTrue(state.label.contains(mode == "lit" ? "Goodnight" : "Phone used after bedtime. Last night did not count."), state.label)
            shot(mode == "lit" ? "fire-lit-card" : "fire-dying-card")
            if mode == "dying" {
                for _ in 0..<5 { app.swipeDown() }
                sleep(3)
                shot("fire-dying-after")
            }
            app.terminate()
        }
    }

    func testPickAProfilePictureInSettings() {
        dismissSystemAlerts()
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "2", "-noCloud", "-uiTestSeed", "demo"]
        app.launch()
        let row = app.buttons["avatar-row"]
        for _ in 0..<4 where !row.exists { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "no Profile picture row")
        let panda = app.buttons["avatar-14"]
        XCTAssertTrue(row.tapUntil { panda.exists }, "the picker did not open")
        shot("avatar-picker")
        panda.tap()
        XCTAssertTrue(app.buttons["Profile picture: panda"].waitForExistence(timeout: 5), "the choice is saved and shown")
    }

    func testPersonalAndGroupsShowSeparateHabitsAndAGroupCanBeNudged() {
        dismissSystemAlerts()
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo"]
        app.launch()
        let modes = app.segmentedControls["today-mode"]
        XCTAssertTrue(modes.waitForExistence(timeout: 10))
        // Personal: only my own habit.
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Drink water'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Read 20 pages'")).firstMatch.exists)
        shot("today-personal")
        // Groups: the two group habits and "New group streak".
        modes.buttons["Groups"].tap()
        let read = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Read Together'")).firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Drink water'")).firstMatch.exists)
        app.swipeUp()
        XCTAssertTrue(app.buttons["new-group-streak"].waitForExistence(timeout: 5))
        app.swipeDown()
        shot("today-groups")
        // The reading group page: my streak first, the group streak, "3 of 5 done, needs 3", and the marks after names.
        let opened = read.tapUntil { app.staticTexts["group-streak"].exists }
        if !opened { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\nTREE-DUMP-END") }
        XCTAssertTrue(opened, "the reading group did not open")
        XCTAssertTrue(app.staticTexts["my-streak"].exists)
        XCTAssertTrue(app.staticTexts["group-tally"].waitForExistence(timeout: 5))
        let sam = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sam, checked in, 100 day streak'")).firstMatch
        for _ in 0..<4 where !sam.exists { app.swipeUp() }
        XCTAssertTrue(sam.exists, "Sam shows 💯 on day 100")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Mia, checked in, 9 day streak'")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Lena, not yet'")).firstMatch.exists)
        let kaiRisk = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Kai, streak about to end'")).firstMatch.exists
        XCTAssertTrue(kaiRisk, "Kai shows ⌛ (his day ends soon)")
        let groupStreak = app.staticTexts["group-streak"]
        for _ in 0..<4 where groupStreak.frame.minY > 150 { app.swipeUp() }
        shot("group-marks")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        // The sleep group: Kai has not checked in, so he can be nudged once; Sam was nudged already.
        let sleep = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Bed by 11'")).firstMatch
        for _ in 0..<4 where !sleep.isHittable { app.swipeUp() }
        let nudge = app.buttons["nudge-button"].firstMatch
        XCTAssertTrue(sleep.tapUntil { app.staticTexts["group-streak"].exists || nudge.exists }, "the group page did not open")
        for _ in 0..<6 where !nudge.exists || !nudge.isHittable { app.swipeUp() }
        XCTAssertTrue(nudge.waitForExistence(timeout: 5), "no Nudge button")
        XCTAssertTrue(app.staticTexts["nudged-label"].exists, "Sam shows Nudged")
        shot("group-nudge")
        // A bigger demo group puts the button near the floating tab bar: tap until one more person shows Nudged.
        let labels = app.staticTexts.matching(identifier: "nudged-label")
        let before = labels.count
        XCTAssertTrue(nudge.tapUntil { labels.count > before }, "a friend is Nudged after the tap")
    }
}
