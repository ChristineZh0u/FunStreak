import XCTest
@testable import FunStreak

/// Feed comments: the on-device word list. Normal words pass, listed words (and simple look-alikes) do not.
final class CommentFilterTests: XCTestCase {
    func testNormalTextPasses() {
        for t in ["Well done!", "Great job today", "Scunthorpe is a town", "Assess the class", "我们明天继续", "加油，坚持就是胜利", "You did it 💪"] {
            XCTAssertFalse(CommentFilter.blocks(t), t)
        }
    }

    func testListedWordsAreBlockedInEnglishAndChinese() {
        for t in ["you are a bitch", "FUCK this", "what a b1tch", "你这个傻逼", "去死吧"] {
            XCTAssertTrue(CommentFilter.blocks(t), t)
        }
        XCTAssertTrue(CommentFilter.blocks("SHIT"))
        XCTAssertTrue(CommentFilter.blocks("again, fuck"))
    }
}
