import XCTest

/// Feed F2: the tab, its items and its empty state (seeded data, no iCloud).
final class FeedUITests: XCTestCase {
    func launch(_ seed: String) -> XCUIApplication {
        let app = XCUIApplication()
        // The Feed tab by launch argument (a tap is undone when the root redraws with `-selectedTab`, test-only).
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "1", "-noCloud", "-uiTestSeed", seed]
        app.launch()
        if app.buttons["Not now"].waitForExistence(timeout: 2) { app.buttons["Not now"].tap() }
        return app
    }

    func testTheFeedShowsGroupActivity() {
        let app = launch("feed")
        XCTAssertTrue(app.tabBars.buttons["Feed"].waitForExistence(timeout: 5))
        let sam = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sam checked in'")).firstMatch
        XCTAssertTrue(sam.waitForExistence(timeout: 5), "Sam's check-in is in the Feed")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '7 day streak'")).firstMatch.exists,
                      "Sam's 7-day milestone")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sam joined'")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'You checked in'")).firstMatch.exists)
        // No "0 likes": a card with no likes shows just the heart.
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label == '0 likes'")).firstMatch.exists)
    }

    func testTheFeedHasAnEmptyStateWithoutSharedStreaks() {
        let app = launch("one")
        XCTAssertTrue(app.descendants(matching: .any)["feed-empty"].waitForExistence(timeout: 5))
    }
}

extension FeedUITests {
    /// F4: a heart toggles at once, counts, and says "Not sent yet" while it waits (no iCloud in UI tests).
    func testAHeartTogglesAndCounts() {
        let app = launch("feed")
        let heart = app.buttons.matching(identifier: "feed-like").firstMatch
        XCTAssertTrue(heart.waitForExistence(timeout: 5))
        XCTAssertEqual(heart.label, "Like")
        heart.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'feed-like' AND label == 'Unlike'")).firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'feed-like-count' AND label == '1 like'")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Not sent yet"].exists || app.descendants(matching: .any)["Not sent yet"].exists)
        app.buttons.matching(NSPredicate(format: "identifier == 'feed-like-count' AND label == '1 like'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["You"].waitForExistence(timeout: 3), "who liked it")
        app.buttons["Done"].tap()
        app.buttons.matching(NSPredicate(format: "identifier == 'feed-like' AND label == 'Unlike'")).firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'feed-like' AND label == 'Like'")).firstMatch.waitForExistence(timeout: 3))
    }
}

extension FeedUITests {
    /// Comments: open the sheet from a card, accept the rules once, send, see it, take it back.
    func testACommentCanBeWrittenAndDeleted() {
        let app = launch("feed")
        let open = app.buttons.matching(identifier: "feed-comment-button").firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        open.tap()
        let field = app.descendants(matching: .any)["feed-comment-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["comment-empty"].exists, "empty state")
        field.tap()
        field.typeText("Nice one")
        app.buttons["feed-send"].tap()
        let agree = app.buttons["photo-rules-agree"]
        XCTAssertTrue(agree.waitForExistence(timeout: 5), "the rules come before the first comment")
        agree.tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Nice one'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "my comment shows at once")
        // Delete is behind ··· (More actions) and asks first.
        XCTAssertTrue(app.buttons["comment-more"].firstMatch.tapUntil { app.buttons["Delete comment"].exists })
        shot(app, "comment-more-menu")
        app.buttons["Delete comment"].firstMatch.tap()
        let confirm = app.alerts["Delete this comment?"].buttons["Delete"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "it asks first")
        confirm.tap()
        XCTAssertTrue(app.descendants(matching: .any)["comment-empty"].waitForExistence(timeout: 5), "taken back")
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    /// Build B: a card with the big photo (selfie inset inside it), the streak chip and the group; a tap opens the post page.
    func testACardShowsTheBigPhotoAndOpensThePostPage() {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "1", "-noCloud", "-uiTestSeed", "demo"]
        app.launch()
        if app.buttons["Not now"].waitForExistence(timeout: 3) { app.buttons["Not now"].tap() }
        XCTAssertTrue(app.tabBars.buttons["Feed"].waitForExistence(timeout: 10))
        let photo = app.buttons["feed-photo"].firstMatch
        for _ in 0..<8 where !(photo.exists && photo.isHittable) { app.swipeUp() }
        XCTAssertTrue(photo.waitForExistence(timeout: 5), "a big photo in the Feed")
        XCTAssertTrue(app.staticTexts["feed-streak-chip"].firstMatch.exists, "the poster's streak chip")
        shot(app, "feed-card")
        let mia = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Mia checked in'")).firstMatch
        for _ in 0..<4 where !(mia.exists && mia.isHittable) { app.swipeUp() }
        XCTAssertTrue(mia.waitForExistence(timeout: 5))
        let bar = app.navigationBars["Post details"]
        XCTAssertTrue(mia.tapUntil { bar.exists }, "the post page did not open")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Comments ('")).firstMatch.exists)
        shot(app, "post-page")
    }

    /// Build A: Share a Moment (a demo dual photo, the simulator has no camera) for a habit in two groups, then Posted!.
    func testShareAMomentAndPosted() {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "0", "-noCloud", "-uiTestSeed", "demo", "-openShare", "-sharePhoto"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Share a Moment"].waitForExistence(timeout: 15), "Share a Moment opened")
        XCTAssertTrue(app.descendants(matching: .any)["post-target"].exists, "the group and habit row")
        XCTAssertTrue(app.switches["post-to-Work Friends"].exists, "a habit in two groups: Post to each")
        XCTAssertTrue(app.buttons["post-choose"].exists, "Photo from the library")
        XCTAssertTrue(app.buttons["post-mode-dual"].exists)
        XCTAssertTrue(app.buttons["post-remove-photo"].exists, "the photo is there")
        shot(app, "share-a-moment")
        app.terminate()
        app.launchArguments += ["-postedDemo"]
        app.launch()
        XCTAssertTrue(app.staticTexts["posted-title"].waitForExistence(timeout: 15), "Posted!")
        XCTAssertTrue(app.descendants(matching: .any)["posted-streak"].firstMatch.exists, "the group streak")
        XCTAssertTrue(app.buttons["posted-view-group"].exists)
        shot(app, "posted")
        app.buttons["posted-view-group"].tap()
        XCTAssertTrue(app.staticTexts["group-streak"].waitForExistence(timeout: 10), "View in Group opens the group")
    }
}
