import XCTest
@testable import FunStreak

final class FirePlaybackTests: XCTestCase {
    func testNormalWhenTheAppIsActiveAndTodayIsOnScreen() {
        XCTAssertEqual(FirePlayback.decide(reduceMotion: false, lowPower: false, appActive: true, onScreen: true), .normal)
    }

    func testPausedWhenInactiveOrOffScreen() {
        XCTAssertEqual(FirePlayback.decide(reduceMotion: false, lowPower: false, appActive: false, onScreen: true), .paused)
        XCTAssertEqual(FirePlayback.decide(reduceMotion: false, lowPower: false, appActive: true, onScreen: false), .paused)
    }

    func testReduceMotionIsAlwaysStill() {
        XCTAssertEqual(FirePlayback.decide(reduceMotion: true, lowPower: false, appActive: true, onScreen: true), .still)
        XCTAssertEqual(FirePlayback.decide(reduceMotion: true, lowPower: true, appActive: false, onScreen: false), .still)
    }

    func testLowPowerModeIsASlowLoopNotAFrozenPicture() {
        let p = FirePlayback.decide(reduceMotion: false, lowPower: true, appActive: true, onScreen: true)
        XCTAssertEqual(p, .slow)
        XCTAssertEqual(p.fps(normal: 9), 3)
        XCTAssertEqual(p.fps(normal: 2.5), 2.5, "the smoulder is already slower than that")
        XCTAssertEqual(FirePlayback.normal.fps(normal: 9), 9)
    }
}

final class FeedOrderTests: XCTestCase {
    let today = LocalDay(year: 2026, month: 12, day: 7)

    func item(_ id: String, day: LocalDay, kind: FeedItem.Kind = .checkin) -> FeedItem {
        FeedItem(id: id, kind: kind, streakID: UUID(), userID: "_a", name: "A", day: day, n: 0, unit: .day, isMe: false)
    }

    func sorted(_ items: [FeedItem], seen: [String: Date]) -> [String] {
        // The builder's own comparator, through its public sort key.
        items.sorted { a, b in
            let da = min(a.day, today), db = min(b.day, today)
            if da != db { return da > db }
            let ta = FeedBuilder.postTime(a, seen), tb = FeedBuilder.postTime(b, seen)
            if ta != tb { return ta > tb }
            if a.rank != b.rank { return a.rank < b.rank }
            return a.id < b.id
        }.map(\.id)
    }

    func testNewestPostFirstInsideADayByWhenItWasPosted() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let ids = sorted([item("old", day: today), item("new", day: today), item("mid", day: today)],
                         seen: ["old": t, "mid": t.addingTimeInterval(60), "new": t.addingTimeInterval(120)])
        XCTAssertEqual(ids, ["new", "mid", "old"])
    }

    func testADayStillComesBeforeTheTimeAndLikesNeverMoveAnItem() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let ids = sorted([item("yesterday-late", day: today.adding(-1)), item("today-early", day: today)],
                         seen: ["yesterday-late": t.addingTimeInterval(9999), "today-early": t])
        XCTAssertEqual(ids, ["today-early", "yesterday-late"])
        // The key reads only the item's own times, so a like or a comment cannot change the order.
        XCTAssertEqual(FeedBuilder.postTime(item("x", day: today), ["x": t]), t)
    }

    func testAPhotoPostUsesItsOwnTime() {
        var i = item("p", day: today)
        let own = Date(timeIntervalSince1970: 1_700_000_000)
        i.photo = SharedPhoto(userID: "_a", day: today, name: "p-1", gen: 1, createdAt: own, rev: 1, caption: nil, hasImage: nil)
        XCTAssertEqual(FeedBuilder.postTime(i, ["p": Date()]), own)
    }

    func testItemsFirstSeenAfterTheHoldTimeWaitBehindThePill() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let a = item("a", day: today), b = item("b", day: today)
        let shown = FeedView.visible([b, a], heldAfter: t, seen: ["a": t.addingTimeInterval(-5), "b": t.addingTimeInterval(5)])
        XCTAssertEqual(shown.map(\.id), ["a"], "b arrived while reading further down")
        XCTAssertEqual(FeedView.visible([b, a], heldAfter: nil, seen: [:]).map(\.id), ["b", "a"], "at the top nothing is held")
    }
}

final class LanguageChoiceTests: XCTestCase {
    func testThePhonesLanguagePicksTheHighlightedButton() {
        XCTAssertEqual(LanguageChoice.preselected(preferred: ["zh-Hans-CN", "en-US"]), .zhHans)
        XCTAssertEqual(LanguageChoice.preselected(preferred: ["zh-Hant-TW"]), .zhHans, "the closest of the two")
        XCTAssertEqual(LanguageChoice.preselected(preferred: ["en-GB"]), .en)
        XCTAssertEqual(LanguageChoice.preselected(preferred: ["fr-FR"]), .en)
        XCTAssertEqual(LanguageChoice.preselected(preferred: []), .en)
    }

    func testOnlyAFreshInstallSeesItAndOnlyOnce() {
        XCTAssertTrue(LanguageChoice.shouldShow(chosen: false, hasData: false, forced: false, seeded: false))
        XCTAssertFalse(LanguageChoice.shouldShow(chosen: true, hasData: false, forced: false, seeded: false), "shown once")
        XCTAssertFalse(LanguageChoice.shouldShow(chosen: false, hasData: true, forced: false, seeded: false), "existing users skip it")
        XCTAssertFalse(LanguageChoice.shouldShow(chosen: false, hasData: false, forced: false, seeded: true), "UI-test seeds are not fresh installs")
        XCTAssertTrue(LanguageChoice.shouldShow(chosen: true, hasData: true, forced: true, seeded: true), "the UI test can force it")
    }
}
