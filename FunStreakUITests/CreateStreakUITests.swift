import XCTest

/// "The page goes blank after I create a new streak": every way to create a habit or a group, and what the page shows
/// right after Save. Each path must show the new item (or the page it belongs on), never a blank screen.
final class CreateStreakUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/create-\(name).png"))
        }
    }

    private func launch(seed: String, mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        // No `-todayMode`: as a launch argument it would pin the switch, and the app moves it after a Save.
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", seed]
        app.launch()
        if app.buttons["Not now"].waitForExistence(timeout: 2) { app.buttons["Not now"].tap() }
        let segment = app.segmentedControls["today-mode"].buttons[mode == "groups" ? "Groups" : "Personal"]
        XCTAssertTrue(segment.waitUntilHittable(), "the Personal | Groups switch")
        XCTAssertTrue(segment.tapUntil { segment.isSelected })
        return app
    }

    /// Something a person can read is on screen: a navigation bar title, the Today header, or a list row.
    private func notBlank(_ app: XCUIApplication) -> Bool {
        app.buttons["New habit"].exists || app.navigationBars.staticTexts.count > 0 || app.staticTexts["group-streak"].exists
    }

    private func type(_ app: XCUIApplication, name: String) {
        let field = app.textFields["Sleep before 11pm"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the editor opened")
        field.tap(); field.typeText(name)
    }

    private func save(_ app: XCUIApplication, bar: String) {
        let save = app.navigationBars[bar].buttons["Save"]
        XCTAssertTrue(save.waitUntilHittable(), "Save")
        save.tap()
        XCTAssertTrue(app.navigationBars[bar].waitUntilGone(timeout: 10), "the editor closed")
        RunLoop.current.run(until: Date().addingTimeInterval(2))      // let the page settle (a blank shows here)
    }

    private func habitRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func report(_ app: XCUIApplication, _ path: String, shows: Bool) {
        let blank = !notBlank(app)
        print("CREATE \(path): shows-new=\(shows) blank=\(blank) bars=\(app.navigationBars.allElementsBoundByIndex.map(\.identifier))")
        shot(path)
        if blank { print("CREATE TREE \(path)\n" + app.debugDescription.prefix(3000)) }
        XCTAssertFalse(blank, "\(path): the page is blank")
        XCTAssertTrue(shows, "\(path): the new item is not shown")
    }

    private func pick(_ app: XCUIApplication, repeat label: String) {
        let row = app.buttons["repeat-row"].firstMatch
        for _ in 0..<5 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.tapUntil { app.navigationBars["Repeat"].exists })
        let option = app.buttons[label].firstMatch.exists ? app.buttons[label].firstMatch : app.staticTexts[label].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5)); option.tap()
        app.navigationBars["Repeat"].buttons.element(boundBy: 0).tap()
    }

    // MARK: personal habits

    func testDailyHabitOnAnEmptyTodayPersonal() {
        let app = launch(seed: "empty", mode: "personal")
        XCTAssertTrue(app.buttons["New habit"].tapUntil { app.navigationBars["New habit"].exists })
        type(app, name: "Walk")
        save(app, bar: "New habit")
        report(app, "daily-empty-personal", shows: habitRow(app, "Walk").waitForExistence(timeout: 5))
    }

    func testDailyHabitWhileGroupsIsSelected() {
        let app = launch(seed: "one", mode: "groups")
        XCTAssertTrue(app.buttons["New habit"].tapUntil { app.navigationBars["New habit"].exists })
        type(app, name: "Walk")
        save(app, bar: "New habit")
        report(app, "daily-groups-selected", shows: habitRow(app, "Walk").waitForExistence(timeout: 5))
    }

    func testWeeklyHabitWithExistingHabits() {
        let app = launch(seed: "one", mode: "personal")
        XCTAssertTrue(app.buttons["New habit"].tapUntil { app.navigationBars["New habit"].exists })
        type(app, name: "Swim")
        pick(app, repeat: "Times a week")
        save(app, bar: "New habit")
        report(app, "weekly-existing", shows: habitRow(app, "Swim").waitForExistence(timeout: 5))
    }

    func testSleepHabitOnAnEmptyToday() {
        let app = launch(seed: "empty", mode: "personal")
        XCTAssertTrue(app.buttons["New habit"].tapUntil { app.navigationBars["New habit"].exists })
        type(app, name: "Bed early")
        let sw = app.switches["Sleep habit"]
        XCTAssertTrue(sw.waitForExistence(timeout: 5))
        (sw.switches.firstMatch.exists ? sw.switches.firstMatch : sw).tap()
        save(app, bar: "New habit")
        report(app, "sleep-empty", shows: habitRow(app, "Bed early").waitForExistence(timeout: 5))
    }

    // MARK: groups

    func testNewGroupStreakFromGroupsOnAnEmptyToday() {
        let app = launch(seed: "empty", mode: "groups")
        let newGroup = app.buttons["new-group-streak"]
        XCTAssertTrue(newGroup.waitForExistence(timeout: 10))
        XCTAssertTrue(newGroup.tapUntil { app.navigationBars["New group streak"].exists })
        type(app, name: "Read Together")
        save(app, bar: "New group streak")
        report(app, "group-empty", shows: app.staticTexts["group-streak"].waitForExistence(timeout: 5))
    }

    func testNewGroupStreakWithExistingHabits() {
        let app = launch(seed: "one", mode: "groups")
        let newGroup = app.buttons["new-group-streak"]
        XCTAssertTrue(newGroup.waitForExistence(timeout: 10))
        XCTAssertTrue(newGroup.tapUntil { app.navigationBars["New group streak"].exists })
        type(app, name: "Gym Together")
        save(app, bar: "New group streak")
        report(app, "group-existing", shows: app.staticTexts["group-streak"].waitForExistence(timeout: 5))
        // Back: the Groups list has its card.
        app.navigationBars.buttons.firstMatch.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        report(app, "group-existing-back", shows: app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Gym Together'")).firstMatch.waitForExistence(timeout: 5))
    }

    /// The safety net: a group page whose group is deleted shows "This is not available any more" and Go back.
    func testAGoneGroupShowsNotAvailableNotBlank() {
        let app = launch(seed: "one", mode: "groups")
        let newGroup = app.buttons["new-group-streak"]
        XCTAssertTrue(newGroup.waitForExistence(timeout: 10))
        XCTAssertTrue(newGroup.tapUntil { app.navigationBars["New group streak"].exists })
        type(app, name: "Gone Soon")
        save(app, bar: "New group streak")
        let more = app.buttons["group-more"]
        let delete = app.buttons["Delete shared streak"]
        XCTAssertTrue(more.waitUntilHittable())
        XCTAssertTrue(more.tapUntil { delete.exists })
        let dialog = app.alerts.firstMatch
        XCTAssertTrue(delete.tapUntil { dialog.exists })
        XCTAssertTrue(dialog.buttons["Yes"].tapUntil { !dialog.exists })
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let gone = app.descendants(matching: .any)["not-available"]
        // Deleting may also pop back to the list: either is fine, a blank page is not.
        report(app, "group-deleted", shows: gone.exists || app.buttons["new-group-streak"].exists || habitRow(app, "Gone Soon").exists)
        if gone.exists { XCTAssertTrue(app.buttons["not-available-back"].tapUntil { !gone.exists }) }
    }
}
