import XCTest

/// A friend's check-in, live, through the real sync on the Debug friend demo (fake store, no iCloud). For each screen: when
/// the Feed shows "Sam checked in", when the group page row says "Sam, checked in" with "1 of 3 done", and when the Groups
/// card says it. Times are seconds from Sam's publish (about `checkIn` s after launch).
final class FriendCheckInUITests: XCTestCase {
    private let checkIn = 20.0

    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/friend-\(name).png"))
        }
    }

    private func launch(_ trigger: String, tab: Int, extra: [String] = []) -> (XCUIApplication, Date) {
        let app = XCUIApplication()
        // No `-selectedTab`: as a launch argument it shadows the stored tab and the app could not switch tabs later.
        var extra = extra
        if let i = extra.firstIndex(of: "-friendTabs") { extra[i + 1] = "\(tab)@0," + extra[i + 1] } else { extra += ["-friendTabs", "\(tab)@0"] }
        app.launchArguments = ["-appLanguage", "en", "-noCloud", "-uiTestSeed", "empty", "-todayMode", "groups",
                               "-friendDemo", trigger, "-friendCheckInAfter", "\(Int(checkIn))"] + extra
        app.launch()
        return (app, Date())
    }

    /// Seconds after Sam's publish until `cond`, or nil within `timeout`.
    private func seconds(from launched: Date, timeout: Double, _ cond: () -> Bool) -> Double? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return max(0, Date().timeIntervalSince(launched) - checkIn) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return nil
    }

    private func feedHasSam(_ app: XCUIApplication) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sam checked in'")).firstMatch.exists
    }
    private func pageHasSam(_ app: XCUIApplication) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Sam, checked in'")).firstMatch.exists
            && app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1 of 3 done'")).firstMatch.exists
    }
    private func cardHasSam(_ app: XCUIApplication) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label CONTAINS 'Sam, checked in'")).firstMatch.exists
    }
    /// Waits for the app to switch to that tab (scheduled with `-friendTabs`: tab-bar taps did not switch under XCUITest).
    private func tab(_ app: XCUIApplication, _ name: String, until done: () -> Bool = { false }) {
        let b = app.tabBars.buttons[name]
        let end = Date().addingTimeInterval(40)
        while Date() < end, !(b.isSelected || done()) { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
        XCTAssertTrue(b.isSelected || done(), "the \(name) tab")
    }
    /// The joined group opens by itself (as after a real join): Back shows the Groups list.
    private func toGroupsList(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons.firstMatch
        if app.staticTexts["group-streak"].waitForExistence(timeout: checkIn - 4), back.exists { back.tap() }
    }
    private func openGroupPage(_ app: XCUIApplication) {
        if app.staticTexts["group-streak"].waitForExistence(timeout: checkIn - 4) { return }
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'group-card' AND label BEGINSWITH 'Read Together'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: checkIn - 4), "the demo group is ready")
        XCTAssertTrue(card.tapUntil { app.staticTexts["group-streak"].exists }, "the group page opened")
    }
    private func report(_ name: String, _ parts: [String: Double?]) {
        print("FRIEND \(name): " + parts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.map { String(format: "%.0f s", $0) } ?? "NOT SHOWN")" }.joined(separator: " "))
    }

    /// (g) On the group page; the push comes. Then the Feed.
    func testPushWhileOnTheGroupPage() {
        let (app, t) = launch("push", tab: 0, extra: ["-friendTabs", "1@32"])
        openGroupPage(app)
        XCTAssertFalse(pageHasSam(app)); shot("page-before")
        let page = seconds(from: t, timeout: checkIn + 30) { pageHasSam(app) }
        shot("page-after")
        tab(app, "Feed") { app.staticTexts["Feed"].exists }
        let feed = seconds(from: t, timeout: 30) { feedHasSam(app) }
        report("push/group-page", ["page": page, "feed-after": feed])
        XCTAssertNotNil(page, "the group page shows Sam's check-in by itself")
        XCTAssertNotNil(feed)
    }

    /// (g) On the Feed; the push comes. Then the Groups card and the group page.
    func testPushWhileOnTheFeed() {
        let (app, t) = launch("push", tab: 1, extra: ["-friendTabs", "0@32"])
        let feed = seconds(from: t, timeout: checkIn + 40) { feedHasSam(app) }
        shot("feed-after")
        tab(app, "Today") { app.staticTexts["group-streak"].exists || app.staticTexts["My Groups"].exists }
        let page0 = seconds(from: t, timeout: 10) { pageHasSam(app) }
        toGroupsList(app)
        let card = seconds(from: t, timeout: 10) { cardHasSam(app) }
        shot("card-after")
        openGroupPage(app)
        let page = seconds(from: t, timeout: 10) { pageHasSam(app) }
        report("push/feed", ["feed": feed, "card-after": card, "page-after": page ?? page0])
        XCTAssertNotNil(feed); XCTAssertNotNil(card, "the card agrees with the Feed"); XCTAssertNotNil(page, "the page agrees with the Feed")
    }

    /// (g) On Today > Groups (no polling there); the push comes.
    func testPushWhileOnGroupsList() {
        let (app, t) = launch("push", tab: 0)
        toGroupsList(app)
        let card = seconds(from: t, timeout: checkIn + 30) { cardHasSam(app) }
        shot("groups-after")
        report("push/groups-list", ["card": card])
        XCTAssertNotNil(card)
    }

    /// No push: the group page's own polling finds it.
    func testPollOnTheGroupPage() {
        let (app, t) = launch("poll", tab: 0)
        openGroupPage(app)
        let page = seconds(from: t, timeout: checkIn + 90) { pageHasSam(app) }
        report("poll/group-page", ["page": page])
        XCTAssertNotNil(page, "polling on the group page finds it")
    }

    /// No push, I was on Settings (nothing polls); then I open the Feed and the group page.
    func testNoPushThenIOpenTheScreens() {
        let (app, t) = launch("open", tab: 2, extra: ["-friendTabs", "1@25,0@48"])
        RunLoop.current.run(until: t.addingTimeInterval(checkIn + 5))
        tab(app, "Feed") { app.staticTexts["Feed"].exists }
        let feed = seconds(from: t, timeout: 40) { feedHasSam(app) }
        tab(app, "Today") { app.staticTexts["group-streak"].exists || app.staticTexts["My Groups"].exists }
        let page = seconds(from: t, timeout: 10) { pageHasSam(app) }
        toGroupsList(app)
        let card = seconds(from: t, timeout: 10) { cardHasSam(app) }
        report("open/settings-then-feed+page", ["page": page])
        report("open/settings-then-feed", ["feed": feed, "card-after": card])
        XCTAssertNotNil(feed); XCTAssertNotNil(card)
    }

    /// (a) with a photo post, and Sam ahead of me in Tokyo.
    func testPhotoAndAFriendAheadInTokyo() {
        let (app, t) = launch("push", tab: 0, extra: ["-friendPhoto", "-friendZone", "Asia/Tokyo", "-friendTabs", "1@32"])
        openGroupPage(app)
        // Tokyo is a day ahead in the evening here: counted, or the row says "checked in for tomorrow".
        let page = seconds(from: t, timeout: checkIn + 30) {
            pageHasSam(app) || app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'checked in for tomorrow'")).firstMatch.exists
        }
        shot("tokyo-page")
        tab(app, "Feed") { app.staticTexts["Feed"].exists }
        let feed = seconds(from: t, timeout: 30) { feedHasSam(app) }
        shot("tokyo-feed")
        report("push/photo/tokyo", ["page": page, "feed-after": feed])
        XCTAssertNotNil(feed)
        XCTAssertNotNil(page, "Sam's check-in shows on the group page too")
    }

    /// (h) The friend's day is ahead (here: an older build whose day starts at midnight, at a time between midnight and 4 AM,
    /// or a friend in a time zone ahead). Before the fix the row said "Sam, not yet" while the Feed showed the check-in; now it
    /// says he checked in for tomorrow. The count stays 0 (it is the group's next day). Only meaningful before 4 AM here.
    func testAFriendWhoseDayIsAheadIsShownAsCheckedInForTomorrow() {
        let (app, t) = launch("push", tab: 0, extra: ["-friendMidnight", "-friendZone", "Pacific/Kiritimati"])
        openGroupPage(app)
        let ahead = seconds(from: t, timeout: checkIn + 30) {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'checked in for tomorrow'")).firstMatch.exists
                || pageHasSam(app)
        }
        shot("ahead-page")
        report("push/ahead", ["page": ahead])
        XCTAssertNotNil(ahead, "the row says what happened")
    }
}
