import XCTest
@testable import FunStreak

/// Dates follow the in-app language, not the device (create screen "Starts ...", photo viewer).
final class DateTextTests: XCTestCase {
    func testShortDayUsesTheChosenAppLanguage() {
        let day = LocalDay(year: 2026, month: 12, day: 4)
        let utc = TimeZone(identifier: "UTC")!
        let zh = DateText.shortDay(day, language: .zhHans, timeZone: utc)
        let en = DateText.shortDay(day, language: .en, timeZone: utc)
        XCTAssertTrue(zh.contains("12月") && zh.contains("周五"), zh)
        XCTAssertTrue(en.contains("Dec") && en.contains("Fri"), en)
    }

    func testTheDefaultReadsTheInAppSetting() {
        let saved = UserDefaults.standard.string(forKey: L10n.storageKey)
        defer { UserDefaults.standard.set(saved, forKey: L10n.storageKey) }
        UserDefaults.standard.set("zh-Hans", forKey: L10n.storageKey)
        XCTAssertTrue(DateText.shortDay(LocalDay(year: 2026, month: 12, day: 4), timeZone: TimeZone(identifier: "UTC")!).contains("12月"))
    }
}
