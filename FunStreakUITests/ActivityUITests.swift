import XCTest

final class ActivityUITests: XCTestCase {
    func testTheBellShowsUnreadAndTheListHasLikesAndCommentsNewestFirst() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "en", "-selectedTab", "1", "-noCloud", "-uiTestSeed", "activity"]
        app.launch()
        let bell = app.buttons["activity-bell"]
        XCTAssertTrue(bell.waitForExistence(timeout: 10))
        XCTAssertEqual(bell.value as? String, "3 new", "two likes and a comment are unread")
        XCTAssertTrue(bell.tapUntil { app.buttons["activity-row"].exists })
        let rows = app.buttons.matching(identifier: "activity-row")
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.element(boundBy: 0).label.contains("commented"), "the comment (30 minutes ago) is newest")
        XCTAssertTrue(rows.element(boundBy: 1).label.contains("liked"))
        // Opening the list marks everything seen.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["activity-bell"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["activity-bell"].value as? String, "", "no unread any more")
    }
}
