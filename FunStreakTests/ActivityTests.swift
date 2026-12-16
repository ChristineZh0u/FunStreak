import XCTest
@testable import FunStreak

final class ActivityTests: XCTestCase {
    let s1 = UUID(), s2 = UUID()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let day = LocalDay(year: 2026, month: 12, day: 7)
    let english = ActivityNotifier.Text(tr: { L10n.string($0, language: .en) })

    func like(_ at: Double, on: Bool = true) -> FeedLike { FeedLike(on: on, v: 1, at: t0.addingTimeInterval(at), itemDay: day) }
    func comment(_ item: String, _ text: String, _ at: Double, deleted: Bool = false) -> FeedComment {
        FeedComment(item: item, text: deleted ? nil : text, at: t0.addingTimeInterval(at), itemDay: day, deleted: deleted)
    }

    /// Me (_me) and Sam (_sam), Kai (_kai) in streak s1 "Read". Posts: mine "m1"; Sam's "p1".
    func input(likes: [UserID: [String: FeedLike]] = [:], comments: [UserID: [String: FeedComment]] = [:],
               hidden: Set<UserID> = [], approved: Set<UserID> = ["_me", "_sam", "_kai"]) -> ActivityBuilder.Input {
        ActivityBuilder.Input(me: [s1: "_me"],
                              posts: [ActivityPost(item: "m1", streakID: s1, ownerID: "_me", ownerName: "Me", isMine: true),
                                      ActivityPost(item: "p1", streakID: s1, ownerID: "_sam", ownerName: "Sam", isMine: false)],
                              likes: [s1: likes], comments: [s1: comments],
                              names: [s1: ["_me": "Me", "_sam": "Sam", "_kai": "Kai"]], streakNames: [s1: "Read"],
                              approved: [s1: approved], hidden: hidden)
    }

    // MARK: builder

    func testLikesAndCommentsOnMyPostsAreNewestFirst() {
        let e = ActivityBuilder.events(input(likes: ["_sam": ["m1": like(10)]], comments: ["_kai": ["c1": comment("m1", "Nice!", 20)]]))
        XCTAssertEqual(e.map(\.kind), [.comment, .like])
        XCTAssertEqual(e.map(\.name), ["Kai", "Sam"])
        XCTAssertEqual(e[0].text, "Nice!")
    }

    func testNeverMyOwnActionsAndNeverLikesOnOthersPosts() {
        let e = ActivityBuilder.events(input(likes: ["_me": ["m1": like(1)], "_sam": ["p1": like(2)]],
                                             comments: ["_me": ["c0": comment("m1", "me", 3)]]))
        XCTAssertTrue(e.isEmpty, "my own like, my own comment, and a like on Sam's post are not activity: \(e)")
    }

    func testACommentOnAPostWhereIAlsoCommentedIsActivityOtherwiseNot() {
        var cs: [UserID: [String: FeedComment]] = ["_kai": ["k1": comment("p1", "Same here", 30)]]
        XCTAssertTrue(ActivityBuilder.events(input(comments: cs)).isEmpty, "I never commented on Sam's post")
        cs["_me"] = ["c1": comment("p1", "Well done", 10)]
        let e = ActivityBuilder.events(input(comments: cs))
        XCTAssertEqual(e.map(\.kind), [.alsoComment])
        XCTAssertEqual(e[0].ownerName, "Sam")
    }

    func testHiddenPeopleRemovedPeopleFilteredTextTakenBackLikesAndDeletedCommentsAreLeftOut() {
        let likes: [UserID: [String: FeedLike]] = ["_sam": ["m1": like(1)], "_kai": ["m1": like(2, on: false)]]
        let cs: [UserID: [String: FeedComment]] = ["_sam": ["a": comment("m1", "操你妈", 3), "b": comment("m1", "", 4, deleted: true)],
                                                    "_kai": ["c": comment("m1", "ok", 5)]]
        XCTAssertEqual(ActivityBuilder.events(input(likes: likes, comments: cs)).map(\.id.self).count, 2, "Sam's like and Kai's ok comment")
        XCTAssertEqual(ActivityBuilder.events(input(likes: likes, comments: cs, hidden: ["_sam"])).map(\.name), ["Kai"], "hidden people")
        XCTAssertEqual(ActivityBuilder.events(input(likes: likes, comments: cs, approved: ["_me", "_sam"])).map(\.name), ["Sam"], "not approved")
    }

    func testUnreadCountsEverythingNewerThanTheLastLook() {
        let e = ActivityBuilder.events(input(likes: ["_sam": ["m1": like(10)]], comments: ["_kai": ["c1": comment("m1", "Nice!", 20)]]))
        XCTAssertEqual(ActivityBuilder.unread(e, since: nil), 2)
        XCTAssertEqual(ActivityBuilder.unread(e, since: t0.addingTimeInterval(15)), 1)
        XCTAssertEqual(ActivityBuilder.unread(e, since: t0.addingTimeInterval(25)), 0)
    }

    func testTheSameDataGivesTheSameIds() {
        let a = ActivityBuilder.events(input(likes: ["_sam": ["m1": like(10)]]))
        let b = ActivityBuilder.events(input(likes: ["_sam": ["m1": like(10)]]))
        XCTAssertEqual(a.map(\.id), b.map(\.id))
    }

    // MARK: notifications

    func events(_ likes: [UserID: [String: FeedLike]] = [:], _ cs: [UserID: [String: FeedComment]] = [:]) -> [ActivityEvent] {
        ActivityBuilder.events(input(likes: likes, comments: cs))
    }

    func plan(_ e: [ActivityEvent], _ st: inout ActivityNotifier.State, at: Double, enabled: Bool = true, active: Bool = false) -> [ActivityNote] {
        ActivityNotifier.plan(events: e, state: &st, now: t0.addingTimeInterval(at), enabled: enabled, appActive: active, text: english)
    }

    func testTheFirstRunAnnouncesNothingOld() {
        var st = ActivityNotifier.State()
        XCTAssertTrue(plan(events(["_sam": ["m1": like(1)]]), &st, at: 100).isEmpty)
        XCTAssertTrue(plan(events(["_sam": ["m1": like(1)]]), &st, at: 200).isEmpty, "and it stays quiet about them")
    }

    func testANewLikeAndANewCommentAreAnnouncedOnceWithTheRightWords() {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0)
        let e = events(["_sam": ["m1": like(10)]])
        let n1 = plan(e, &st, at: 300)
        XCTAssertEqual(n1.map(\.body), ["Sam liked your check-in"])
        XCTAssertEqual(n1.first?.title, "Read")
        XCTAssertTrue(plan(e, &st, at: 301).isEmpty, "never twice")
        let e2 = events(["_sam": ["m1": like(10)]], ["_kai": ["c1": comment("m1", "Nice!", 400)]])
        XCTAssertEqual(plan(e2, &st, at: 800).map(\.body), ["Kai commented on your post: “Nice!”"])
    }

    func testAlsoCommentedSaysWhoseWordsThePostIs() {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0)
        var cs: [UserID: [String: FeedComment]] = ["_me": ["c1": comment("p1", "Well done", 1)], "_kai": ["k1": comment("p1", "Same", 50)]]
        _ = cs
        cs["_kai"] = ["k1": comment("p1", "Same", 50)]
        XCTAssertEqual(plan(events([:], cs), &st, at: 900).map(\.body), ["Kai also commented on Sam's post: “Same”"])
    }

    func testABurstOnOnePostIsOneNotificationAfterTwoMinutesAndASummary() {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0)
        let l1: [UserID: [String: FeedLike]] = ["_sam": ["m1": like(10)]]
        XCTAssertEqual(plan(events(l1), &st, at: 300).count, 1)
        // Two more likes within two minutes: held back.
        let l2: [UserID: [String: FeedLike]] = ["_sam": ["m1": like(10)], "_kai": ["m1": like(320)]]
        XCTAssertTrue(plan(events(l2), &st, at: 330).isEmpty, "max one per post per 2 minutes")
        // Later the held ones go out as one line.
        var more = l2; more["_zed"] = ["m1": like(340)]
        var input = input(likes: more); input.names[s1]?["_zed"] = "Zed"; input.approved[s1]?.insert("_zed")
        let later = plan(ActivityBuilder.events(input), &st, at: 500)
        XCTAssertEqual(later.count, 1)
        XCTAssertEqual(later.first?.body, "Zed and 1 other liked your check-in")
    }

    func testTwoPostsDoNotHoldEachOtherBackAndThreadsAreSeparate() {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0)
        var cs: [UserID: [String: FeedComment]] = ["_me": ["c1": comment("p1", "Hi", 1)]]
        cs["_sam"] = ["s1": comment("m1", "On yours", 10)]
        cs["_kai"] = ["k1": comment("p1", "On Sam's", 11)]
        let notes = plan(events(["_sam": ["m1": like(12)]], cs), &st, at: 300)
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(Set(notes.map(\.thread)).count, 2)
    }

    func testTheSwitchOffAndTheAppInFrontPostNothingAndDoNotSaveItForLater() {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0)
        let e = events(["_sam": ["m1": like(10)]])
        XCTAssertTrue(plan(e, &st, at: 300, enabled: false).isEmpty)
        XCTAssertTrue(plan(e, &st, at: 301, enabled: true).isEmpty, "turning it on later does not announce the old ones")
        let e2 = events(["_sam": ["m1": like(10)], "_kai": ["m1": like(400)]])
        XCTAssertTrue(plan(e2, &st, at: 500, active: true).isEmpty, "the app is in front: the dot on the bell is the news")
        XCTAssertTrue(plan(e2, &st, at: 900).isEmpty)
    }

    func testHiddenPeopleAndFilteredTextNeverReachANotification() {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0)
        let inp = input(likes: ["_sam": ["m1": like(10)]], comments: ["_kai": ["c1": comment("m1", "操你妈", 20)]], hidden: ["_sam"])
        XCTAssertTrue(plan(ActivityBuilder.events(inp), &st, at: 300).isEmpty)
    }
}
