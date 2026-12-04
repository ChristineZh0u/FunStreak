import XCTest
@testable import FunStreak

/// F0 (feed review #10): names and texts from other people lose bidi overrides, zero-width spaces and control characters,
/// but keep emoji sequences (ZWJ) and Chinese text.
final class TextCleanTests: XCTestCase {
    func testHazardsAreStrippedAndEmojiStay() {
        let hostile = "Sam\u{202E}evil\u{2066}x\u{2069}\u{200B}y\u{0007}\u{7F}"
        XCTAssertEqual(Limits.clean(hostile, max: 40), "Samevilxy")
        XCTAssertEqual(Limits.clean("👩‍👩‍👧 一起散步", max: 40), "👩‍👩‍👧 一起散步")
        XCTAssertEqual(Limits.clean(String(repeating: "长", count: 60), max: 40).count, 40)
    }
}
