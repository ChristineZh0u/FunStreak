import XCTest

/// My own post: Edit caption, Change photo and Delete post (with Cancel) on the post page; a friend's post has none of them.
/// Real sync on the Debug friend demo (fake store): I check in and post "Read on the bus"; Sam posts a photo too.
final class MyPostUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/mypost-\(name).png"))
        }
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-noCloud", "-uiTestSeed", "empty", "-friendDemo", "push",
                               "-friendCheckInAfter", "4", "-friendPhoto", "-myPost", "-friendTabs", "1@0"] + extra
        app.launch()
        return app
    }

    private func card(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'feed-item' AND label CONTAINS %@", text)).firstMatch
    }

    /// Opens the post page of the card that contains `text`.
    private func openPost(_ app: XCUIApplication, _ text: String) {
        let c = card(app, containing: text)
        XCTAssertTrue(c.waitForExistence(timeout: 60), "the post \(text) is in the Feed")
        let page = app.navigationBars["Post details"]
        // The card header (name and time) opens the post page; the photo would open the viewer instead.
        for _ in 0..<6 where !c.isHittable { app.swipeUp(velocity: .slow) }
        let opened = c.tapUntil { page.exists }
        if !opened { shot("open-fail"); print("MYPOST TREE\n" + app.debugDescription.prefix(6000)) }
        XCTAssertTrue(opened, "the post page opened")
    }

    private func menuItem(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let more = app.buttons["my-post-more"]
        if !more.waitUntilHittable() {
            shot("menu-missing")
            print("MYPOST NAV\n" + app.navigationBars.firstMatch.debugDescription.prefix(3000))
        }
        XCTAssertTrue(more.waitUntilHittable(), "More actions on my post")
        let item = app.buttons[name]
        XCTAssertTrue(more.tapUntil { item.exists }, "\(name) in the menu")
        return item
    }

    func testEditCaptionKeepsTheTimeAndSaysEdited() {
        let app = launch()
        openPost(app, "Read on the bus")
        menuItem(app, "Edit caption").tap()
        let field = app.textFields["edit-caption-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // Tap at the end of the text, then delete it all ("Read on the bus" is 15 characters).
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20))
        XCTAssertEqual((field.value as? String).map { $0 == "Read on the bus" ? "not cleared" : "ok" } ?? "ok", "ok")
        field.typeText("Read on the train home")
        app.buttons["edit-caption-save"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Read on the train home'")).firstMatch.waitForExistence(timeout: 10),
                      "the new caption shows")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Read on the bus'")).firstMatch.exists, "the old caption is gone")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'edited'")).firstMatch.waitForExistence(timeout: 5),
                      "'edited' next to the time")
        shot("edited")
    }

    func testChangePhotoSavesANewPhoto() {
        let app = launch(["-changePhotoDemo"])
        openPost(app, "Read on the bus")
        menuItem(app, "Change photo").tap()
        let save = app.buttons["change-photo-save"]
        XCTAssertTrue(save.waitUntilHittable())
        shot("change-photo")
        save.tap()
        XCTAssertTrue(save.waitUntilGone(timeout: 15), "the sheet closes after Save")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'edited'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Read on the bus'")).firstMatch.exists, "the note stays")
    }

    func testDeletePostAsksFirstCancelKeepsItAndDeleteKeepsTheCheckIn() {
        let app = launch()
        openPost(app, "Read on the bus")
        menuItem(app, "Delete post").tap()
        let alert = app.alerts["Delete this post?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        shot("delete-confirm")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Read on the bus'")).firstMatch.exists, "Cancel keeps it")
        menuItem(app, "Delete post").tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Delete"].tap()
        XCTAssertTrue(app.navigationBars["Post details"].waitUntilGone(timeout: 10), "the post page closes")
        XCTAssertTrue(card(app, containing: "Read on the bus").waitUntilGone(timeout: 10), "the post is gone from the Feed")
        // The check-in is still there (and still counted): my check-in card stays, without the note.
        let mine = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'feed-item' AND label BEGINSWITH 'You'")).firstMatch
        XCTAssertTrue(mine.waitForExistence(timeout: 5), "my check-in stays")
    }

    func testAFriendsPostHasNoEditOrDelete() {
        let app = launch()
        openPost(app, "Read on the train")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(app.buttons["my-post-more"].exists, "no Edit or Delete on Sam's post")
        shot("friend-post")
    }

    /// The photo viewer of my post has the same menu; a friend's photo keeps Report and Hide.
    func testThePhotoViewerOfMyPostHasTheMenu() {
        let app = launch()
        let mine = app.buttons["Photo of You"]
        XCTAssertTrue(mine.waitForExistence(timeout: 60))
        for _ in 0..<6 where !mine.isHittable { app.swipeUp(velocity: .slow) }
        let more = app.buttons["my-post-more"]
        XCTAssertTrue(mine.tapUntil { more.exists }, "More actions in the viewer of my photo")
        XCTAssertTrue(more.tapUntil { app.buttons["Delete post"].exists })
        XCTAssertTrue(app.buttons["Edit caption"].exists && app.buttons["Change photo"].exists)
        shot("viewer-menu")
    }
}
