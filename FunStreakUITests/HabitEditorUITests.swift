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
        // These run on the real on-disk store: a day after earlier runs, "Did you forget to tap in?" can cover Today.
        if app.buttons["Not now"].waitForExistence(timeout: 2) { app.buttons["Not now"].tap() }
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
        // Coming back from Apple's prompt makes the app active again, and on a store with old sleep nights
        // "Did you forget to tap in?" can open on top. It is not part of this flow: close it.
        if app.buttons["Not now"].waitForExistence(timeout: 2) { app.buttons["Not now"].tap() }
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

/// Shared streaks from Today: create one with the section's "+", open it from its card, delete it (Yes/No).
final class SharedStreakUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "one"]
        dismissSystemAlerts()
        app.launch()
    }

    private func card(_ name: String) -> XCUIElement {
        // The shared card (its label says "... together"), not the habit's own row with the same name.
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@ AND (label CONTAINS[c] 'together' OR label CONTAINS[c] 'group streak')", name)).firstMatch
    }

    /// docs/GROUPS_VS_PERSONAL_DESIGN.md: a personal habit stays personal (no "Invite friends" on its page); group streaks
    /// start under Today > Groups with "New group streak".
    func testAPersonalHabitHasNoInviteAndGroupsOffersANewGroupStreak() throws {
        let habit = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Exercise'")).firstMatch
        XCTAssertTrue(habit.waitUntilHittable())
        let menu = app.buttons["habit-menu"]
        XCTAssertTrue(habit.tapUntil { menu.exists }, "the habit screen did not open")
        XCTAssertFalse(app.buttons["invite-friends"].exists, "no Invite friends on a personal habit")
        app.navigationBars.buttons.firstMatch.tap()
        let groups = app.segmentedControls["today-mode"].buttons["Groups"]
        XCTAssertTrue(groups.waitUntilHittable())
        groups.tap()
        let newGroup = app.buttons["new-group-streak"]
        XCTAssertTrue(newGroup.waitForExistence(timeout: 5))
        let bar = app.navigationBars["New group streak"]
        XCTAssertTrue(newGroup.tapUntil { bar.exists }, "New group streak did not open the editor")
    }

    /// A shared streak with nobody else in it: the Today banner opens it; Delete takes it away and the banner goes.
    func testOpenAndDeleteASharedStreakFromTheBanner() throws {
        app.terminate()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "needs"]
        app.launch()
        let banner = app.buttons["needs-you"]
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        let more = app.buttons["group-more"]
        XCTAssertTrue(banner.tapUntil { more.exists }, "the detail did not open")
        XCTAssertFalse(app.buttons["Delete shared streak"].exists, "Delete is not a button on the page")
        let delete = app.buttons["Delete shared streak"]
        let dialog = app.alerts["Delete \u{201C}Read\u{201D}?"]
        XCTAssertTrue(more.tapUntil { delete.exists })
        XCTAssertTrue(delete.tapUntil { dialog.exists })
        XCTAssertTrue(dialog.buttons["No"].tapUntil { !dialog.exists })
        XCTAssertTrue(more.tapUntil { delete.exists })
        XCTAssertTrue(delete.tapUntil { dialog.exists })
        XCTAssertTrue(dialog.buttons["Yes"].tapUntil { !dialog.exists })
        XCTAssertTrue(app.buttons["needs-you"].waitUntilGone(timeout: 10))
        // The habit is personal again: it stays, under Personal.
        let personal = app.segmentedControls["today-mode"].buttons["Personal"]
        if personal.waitForExistence(timeout: 5) { personal.tap() }
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Read'")).firstMatch.waitForExistence(timeout: 5), "the habit stays")
    }

    /// Plan B (D2): Settings > Paste invite link. Text without a link says so; a link without iCloud says sign in.
    func testPastingAnInviteLinkInSettings() throws {
        XCTAssertTrue(app.tabBars.buttons["Settings"].tapUntil { app.staticTexts["settings-title"].exists })
        let field = app.textFields["paste-invite-field"]
        for _ in 0..<8 where !field.exists || !field.isHittable { app.swipeUp() }
        if !field.exists { print("TREE", app.debugDescription) }
        XCTAssertTrue(field.waitUntilHittable(), "no paste field")
        field.tap()
        field.typeText("hello\n")
        let alert = app.alerts["Could not join"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["There is no Fun Streak invite link in what you pasted."].exists)
        alert.buttons["OK"].tap()
        XCTAssertTrue(alert.waitUntilGone(timeout: 5))
        // The `-selectedTab 0` launch argument wins over the saved tab when the root redraws (test-only), so go back.
        if !field.waitForExistence(timeout: 2) {
            app.tabBars.buttons["Settings"].tap()
            for _ in 0..<8 where !field.exists || !field.isHittable { app.swipeUp() }
        }
        XCTAssertTrue(field.waitUntilHittable(), "no paste field")
        field.tap()
        field.typeText("Open this: funstreak://join#v1.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA.X2E\n")
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        XCTAssertTrue(alert.staticTexts["Sign in to iCloud in Settings to join a shared streak."].exists)
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/paste-invite-no-icloud.png"))
        }
        alert.buttons["OK"].tap()
    }

    /// Without iCloud, "Invite people" shows why instead of doing nothing.
    func testInviteWithoutICloudShowsTheSignInAlert() throws {
        app.terminate()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "shared", "-todayMode", "groups"]
        app.launch()
        let row = card("Read")
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        let invite = app.buttons["shared-invite"]
        let opened = row.tapUntil { invite.exists }
        if !opened { print("TREE-DUMP-BEGIN\n\(app.debugDescription)\nTREE-DUMP-END") }
        XCTAssertTrue(opened, "the detail did not open")
        for _ in 0..<6 where !invite.isHittable { app.swipeUp() }
        let alert = app.alerts["Could not invite"]
        XCTAssertTrue(invite.tapUntil { alert.exists }, "tapping Invite did nothing")
        XCTAssertTrue(alert.staticTexts["Sign in to iCloud in Settings to invite people."].exists)
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/invite-no-icloud.png"))
        }
        XCTAssertTrue(alert.buttons["OK"].tapUntil { !alert.exists })
    }

    /// P9 / App Review 1.2: Settings > About shows how to reach the developer.
    func testSettingsShowsTheSupportContact() throws {
        XCTAssertTrue(app.tabBars.buttons["Settings"].tapUntil { app.staticTexts["settings-title"].exists })
        let mail = app.links["xinyinaonao@gmail.com"].exists ? app.links["xinyinaonao@gmail.com"] : app.buttons["xinyinaonao@gmail.com"]
        for _ in 0..<8 where !mail.exists || !mail.isHittable { app.swipeUp() }
        XCTAssertTrue(mail.exists, "no support email in Settings")
        XCTAssertTrue(app.staticTexts["Reported photos are answered within 24 hours."].exists)
    }

    /// Leave, End and Delete live behind "···" (More actions) on the group page; Leave asks first and No keeps the group.
    /// Delete habit is behind the habit page's "···" too.
    func testGroupActionsAreInTheMoreMenuAndLeaveAsksFirst() throws {
        app.terminate()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-todayMode", "groups"]
        app.launch()
        let notNow = app.buttons["Not now"]
        if notNow.waitForExistence(timeout: 4) { notNow.tap() }
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Bed by 11'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let more = app.buttons["group-more"]
        XCTAssertTrue(row.tapUntil { more.exists }, "the group page did not open")
        XCTAssertEqual(more.label, "More actions")
        for name in ["Leave shared streak", "End for everyone", "Delete shared streak"] {
            XCTAssertFalse(app.buttons[name].exists, "\(name) is not a one-tap button on the page")
        }
        let leave = app.buttons["Leave shared streak"]
        XCTAssertTrue(more.tapUntil { leave.exists }, "the menu did not open")
        shot("group-more-menu")
        let dialog = app.alerts["Leave \u{201C}Bed by 11\u{201D}?"]
        XCTAssertTrue(leave.tapUntil { dialog.exists }, "Leave did not ask first")
        XCTAssertTrue(dialog.buttons["No"].tapUntil { !dialog.exists })
        XCTAssertTrue(app.staticTexts["group-streak"].waitForExistence(timeout: 5), "No keeps the group")
        XCTAssertTrue(more.exists)

        // The habit page: Delete is in its "···" menu, in red at the bottom.
        app.terminate()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-todayMode", "personal"]
        app.launch()
        if notNow.waitForExistence(timeout: 4) { notNow.tap() }
        let habit = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Drink water' OR label BEGINSWITH 'Read'")).firstMatch
        XCTAssertTrue(habit.waitForExistence(timeout: 10))
        let menu = app.buttons["habit-menu"]
        XCTAssertTrue(habit.tapUntil { menu.exists }, "the habit page did not open")
        XCTAssertEqual(menu.label, "More actions")
        XCTAssertTrue(menu.tapUntil { app.buttons["Delete"].exists })
        shot("habit-more-menu")
    }

    /// Settings > All my habits lists personal and group habits together; a group habit shows its group.
    func testAllMyHabitsListsGroupAndPersonalHabits() throws {
        app.terminate()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "2", "-noCloud", "-uiTestSeed", "demo"]
        app.launch()
        let notNow = app.buttons["Not now"]
        if notNow.waitForExistence(timeout: 4) { notNow.tap() }
        XCTAssertTrue(app.tabBars.buttons["Settings"].tapUntil { app.staticTexts["settings-title"].exists })
        let all = app.buttons["all-habits"]
        for _ in 0..<6 where !all.isHittable { app.swipeUp() }
        XCTAssertTrue(all.tapUntil { app.navigationBars["All my habits"].exists }, "All my habits did not open")
        XCTAssertTrue(app.staticTexts["Drink water"].waitForExistence(timeout: 5) || app.staticTexts["Read 20 pages"].exists, "a personal habit")
        XCTAssertTrue(app.descendants(matching: .any)["habit-group-badge"].firstMatch.waitForExistence(timeout: 5), "a group habit has its badge")
        shot("all-my-habits")
        // One habit in two groups: its page lists both with members, completed and the group streak, and the one-line rule.
        let bed = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Bed by 11'")).firstMatch
        XCTAssertTrue(bed.tapUntil { app.descendants(matching: .any)["in-groups"].exists }, "the habit page has no In groups")
        let rows = app.descendants(matching: .any)["in-groups"]
        XCTAssertTrue(rows.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Work Friends'")).firstMatch.exists
                      || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Work Friends'")).firstMatch.exists, "the second group")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'counts for each group'")).firstMatch.exists, "the one-line rule")
        shot("habit-in-groups")
    }

    /// The bug "my habit opens the same page again": the group card's "My habit" line opens the habit page, once.
    func testTheGroupCardsMyHabitLineOpensTheHabitOnce() throws {
        app.terminate()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-todayMode", "groups"]
        app.launch()
        if app.buttons["Not now"].waitForExistence(timeout: 4) { app.buttons["Not now"].tap() }
        let line = app.buttons["group-card-my-habit"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        let menu = app.buttons["habit-menu"]
        XCTAssertTrue(line.tapUntil { menu.exists }, "the habit page did not open")
        XCTAssertFalse(app.staticTexts["group-streak"].exists, "not the group page")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["My Groups"].waitForExistence(timeout: 5), "one Back returns to Groups: it was pushed once")
    }

    /// Change my habit: the list (incompatible ones explained), and the confirm with what happens.
    func testChangeMyHabitAsksWithThePlainText() throws {
        app.terminate()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-todayMode", "groups"]
        app.launch()
        if app.buttons["Not now"].waitForExistence(timeout: 4) { app.buttons["Not now"].tap() }
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Read Together'")).firstMatch
        let change = app.buttons["change-my-habit"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(card.tapUntil { change.exists }, "no Change my habit on the group page")
        XCTAssertTrue(change.tapUntil { app.navigationBars["Change my habit"].exists })
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'different schedule'")).firstMatch.exists, "weekly Work out is explained")
        let water = app.buttons["change-habit-Drink water"]
        XCTAssertTrue(water.tapUntil { app.alerts.firstMatch.exists })
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Past days already counted for the group stay'")).firstMatch.exists)
        shot("change-my-habit-confirm")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Change my habit"].exists, "Cancel keeps everything")
    }

    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }
}
