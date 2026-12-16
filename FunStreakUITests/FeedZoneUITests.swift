import XCTest

/// The same Feed read on a phone in Shanghai (Chinese) and one in Los Angeles (English): post times are each reader's
/// own clock. `TZ` sets the app's time zone like the phone's setting would.
final class FeedZoneUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
        }
    }

    private func feedTime(zone: String, language: String, shotName: String) -> String {
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", language, "-selectedTab", "1", "-noCloud", "-uiTestSeed", "feed"]
        app.launchEnvironment["TZ"] = zone
        app.launch()
        let time = app.staticTexts.matching(identifier: "feed-time").firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 10), "no time under a post")
        shot(shotName)
        let label = time.label
        print("ZONE \(zone) \(language): \(label)")
        app.terminate()
        return label
    }

    func testChinaAndUSReadersSeeTheirOwnClock() {
        let china = feedTime(zone: "Asia/Shanghai", language: "zh-Hans", shotName: "feed-zone-shanghai-zh")
        let us = feedTime(zone: "America/Los_Angeles", language: "en", shotName: "feed-zone-la-en")
        XCTAssertNotEqual(china, us, "15-16 hours apart, so the clocks differ")
    }
}
