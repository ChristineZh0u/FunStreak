import XCTest
@testable import FunStreak

final class EmojiTests: XCTestCase {
    // MARK: One-emoji validation

    func testSingleEmojiAccepted() {
        XCTAssertEqual(EmojiValidator.single("💧"), "💧")
        XCTAssertEqual(EmojiValidator.single(" 💪 "), "💪")                 // trimmed
        XCTAssertEqual(EmojiValidator.single("❤️"), "❤️")                   // text symbol with VS16
    }

    func testZWJFamilyFlagAndSkinToneAccepted() {
        XCTAssertNotNil(EmojiValidator.single("👨‍👩‍👧"))                    // ZWJ family
        XCTAssertNotNil(EmojiValidator.single("🏃‍♀️"))                       // ZWJ + gender + VS16
        XCTAssertNotNil(EmojiValidator.single("🇨🇳"))                       // flag
        XCTAssertNotNil(EmojiValidator.single("👍🏽"))                       // skin tone
    }

    func testLettersNumbersAndTwoEmojisRejected() {
        XCTAssertNil(EmojiValidator.single("a"))
        XCTAssertNil(EmojiValidator.single("7"))
        XCTAssertNil(EmojiValidator.single("跑"))
        XCTAssertNil(EmojiValidator.single("💪💧"))                          // two emojis
        XCTAssertNil(EmojiValidator.single(""))
    }

    // MARK: Search

    func testSearchEnglishAndChinese() {
        XCTAssertTrue(EmojiCatalog.search("water").contains { $0.emoji == "💧" })
        XCTAssertTrue(EmojiCatalog.search("水").contains { $0.emoji == "💧" })
        XCTAssertTrue(EmojiCatalog.search("run").contains { $0.emoji == "🏃" })
        XCTAssertTrue(EmojiCatalog.search("跑").contains { $0.emoji == "🏃" })
        XCTAssertTrue(EmojiCatalog.search("READ").contains { $0.emoji == "📚" })   // case-insensitive
        XCTAssertTrue(EmojiCatalog.search("zzqqx").isEmpty)
    }

    // MARK: Recents

    func testRecentsMostRecentFirstNoDuplicatesCappedAtEight() {
        var list: [String] = []
        for e in ["1️⃣", "2️⃣", "3️⃣", "4️⃣", "5️⃣", "6️⃣", "7️⃣", "8️⃣", "9️⃣"] { list = EmojiRecents.adding(e, to: list) }
        XCTAssertEqual(list.count, 8)
        XCTAssertEqual(list.first, "9️⃣")
        XCTAssertFalse(list.contains("1️⃣"))                                  // oldest dropped
        list = EmojiRecents.adding("5️⃣", to: list)                           // re-pick moves to front, no duplicate
        XCTAssertEqual(list.first, "5️⃣")
        XCTAssertEqual(list.filter { $0 == "5️⃣" }.count, 1)
    }

    func testRecentsStoredLocally() {
        let d = UserDefaults(suiteName: "EmojiTests-\(UUID())")!
        EmojiRecents.record("💧", d)
        EmojiRecents.record("💪", d)
        XCTAssertEqual(EmojiRecents.load(d), ["💪", "💧"])
    }

    // MARK: Catalog

    func testCatalogSizeUniqueAndSupportedOnIOS17() {
        let all = EmojiCatalog.all
        XCTAssertTrue((120...160).contains(all.count), "catalog has \(all.count)")
        XCTAssertEqual(Set(all.map(\.emoji)).count, all.count, "no duplicates")
        XCTAssertEqual(EmojiCatalog.sections.count, 10)
        for e in all {
            XCTAssertNotNil(EmojiValidator.single(e.emoji), "\(e.emoji) is one valid emoji")
            XCTAssertFalse(e.en.isEmpty || e.zh.isEmpty, "\(e.emoji) has spoken names in both languages")
            // iOS 17 draws Unicode 15.0 and older; newer code points would show as a box.
            for scalar in e.emoji.unicodeScalars {
                guard let age = scalar.properties.age else { XCTFail("\(e.emoji) unassigned"); continue }
                XCTAssertTrue(age.major < 15 || (age.major == 15 && age.minor == 0), "\(e.emoji) needs Unicode \(age)")
            }
        }
    }

    // MARK: Shared payloads

    func testSharedEmojiLimit() {
        XCTAssertEqual(Limits.emoji("👨‍👩‍👧", fallback: "⭐"), "👨‍👩‍👧")           // ZWJ passes whole
        XCTAssertEqual(Limits.emoji("🇯🇵", fallback: "⭐"), "🇯🇵")                 // flag passes whole
        XCTAssertEqual(Limits.emoji("💪💧🔥", fallback: "⭐"), "💪")                // cut to the first emoji
        XCTAssertEqual(Limits.emoji("💪\u{0007}\u{202E}", fallback: "⭐"), "💪")    // control / bidi stripped
        XCTAssertEqual(Limits.emoji("hello", fallback: "⭐"), "⭐")                 // non-emoji rejected
        XCTAssertEqual(Limits.emoji(String(repeating: "x", count: 10_000), fallback: "⭐"), "⭐")
    }

    func testFamilyDefaultIsOneZWJEmoji() {
        XCTAssertEqual(FriendGroup(name: "F", createdAt: .now, createdDay: LocalDay(year: 2026, month: 1, day: 1),
                                   suggestedGoal: nil, members: []).emoji.count, 1)
    }
}
