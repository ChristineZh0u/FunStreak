import XCTest
@testable import FunStreak

/// New-post notifications, the three switches, the join sort and the time under a post, and the feedback mail body.
final class PostNotifyAndTimeTests: XCTestCase {
    let s1 = UUID(), s2 = UUID()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let today = LocalDay(year: 2026, month: 12, day: 7)
    let english = ActivityNotifier.Text(tr: { L10n.string($0, language: .en) })

    // MARK: helpers

    func post(_ user: String, _ name: String, streak: UUID? = nil, at: Double = 0, note: String? = nil) -> ActivityEvent {
        ActivityEvent(id: "post|\(streak ?? s1)|\(user)|\(at)", kind: .post, streakID: streak ?? s1, item: "i-\(user)-\(at)", userID: user, name: name,
                      text: note, at: t0.addingTimeInterval(at), streakName: "Read", ownerName: name)
    }
    func like(_ at: Double) -> ActivityEvent {
        ActivityEvent(id: "like|\(at)", kind: .like, streakID: s1, item: "m1", userID: "_sam", name: "Sam", text: nil,
                      at: t0.addingTimeInterval(at), streakName: "Read", ownerName: "Me")
    }
    func comment(_ at: Double) -> ActivityEvent {
        ActivityEvent(id: "comment|\(at)", kind: .comment, streakID: s1, item: "m1", userID: "_sam", name: "Sam", text: "Nice",
                      at: t0.addingTimeInterval(at), streakName: "Read", ownerName: "Me")
    }
    func plan(_ e: [ActivityEvent], _ st: inout ActivityNotifier.State, at: Double, switches: NotifySwitches = .init(), active: Bool = false) -> [ActivityNote] {
        ActivityNotifier.plan(events: e, state: &st, now: t0.addingTimeInterval(at), enabled: true, appActive: active,
                              commentsRead: true, switches: switches, text: english)
    }
    /// A state past the first-run baseline.
    func started() -> ActivityNotifier.State {
        var st = ActivityNotifier.State()
        _ = plan([], &st, at: 0)
        return st
    }

    // MARK: new-post rules

    func testANewPostIsAnnouncedOnceWithNameAndStreak() {
        var st = started()
        let n = plan([post("_mia", "Mia", at: 10)], &st, at: 300)
        XCTAssertEqual(n.map(\.body), ["Mia checked in"])
        XCTAssertEqual(n.first?.title, "Read")
        XCTAssertTrue(plan([post("_mia", "Mia", at: 10)], &st, at: 301).isEmpty, "never twice")
    }

    func testTheNoteIsInTheAlertForOnePerson() {
        var st = started()
        XCTAssertEqual(plan([post("_mia", "Mia", at: 10, note: "20 pages")], &st, at: 300).map(\.body), ["Mia checked in: “20 pages”"])
    }

    func testABurstOfPeopleBecomesOneSummaryPerStreakThread() {
        var st = started()
        let burst = [post("_mia", "Mia", at: 10), post("_kai", "Kai", at: 20), post("_zed", "Zed", at: 30)]
        let n = plan(burst, &st, at: 300)
        XCTAssertEqual(n.count, 1)
        XCTAssertEqual(n.first?.body, "Zed and 2 others checked in")
        // A second streak has its own thread.
        let two = plan([post("_ann", "Ann", streak: s2, at: 40)], &st, at: 310)
        XCTAssertEqual(two.count, 1)
        XCTAssertNotEqual(two.first?.thread, n.first?.thread)
    }

    func testOnePostNotificationPerStreakEveryTwoMinutes() {
        var st = started()
        XCTAssertEqual(plan([post("_mia", "Mia", at: 10)], &st, at: 300).count, 1)
        XCTAssertTrue(plan([post("_mia", "Mia", at: 10), post("_kai", "Kai", at: 320)], &st, at: 330).isEmpty, "held for a burst")
        let later = plan([post("_mia", "Mia", at: 10), post("_kai", "Kai", at: 320)], &st, at: 500)
        XCTAssertEqual(later.map(\.body), ["Kai checked in"])
    }

    func testNothingWhileTheAppIsInFrontAndTheFirstRunIsABaseline() {
        var fresh = ActivityNotifier.State()
        XCTAssertTrue(plan([post("_mia", "Mia", at: 1)], &fresh, at: 10).isEmpty, "first run")
        var st = started()
        XCTAssertTrue(plan([post("_mia", "Mia", at: 10)], &st, at: 300, active: true).isEmpty)
        XCTAssertTrue(plan([post("_mia", "Mia", at: 10)], &st, at: 900).isEmpty, "seen while in front: not announced later")
    }

    func testAnUpdateFromABuildWithoutPostAlertsStartsQuiet() throws {
        // A saved state from build 133: a baseline exists, new-post alerts never ran.
        var st = try JSONDecoder().decode(ActivityNotifier.State.self, from: Data(#"{"notified":{},"lastPostedAt":{},"startedAt":0}"#.utf8))
        XCTAssertNil(st.postsStarted)
        let old = [post("_mia", "Mia", at: 1), post("_kai", "Kai", at: 2)]
        XCTAssertTrue(plan(old, &st, at: 100).isEmpty, "the 30-day history is not news")
        XCTAssertEqual(plan(old + [post("_zed", "Zed", at: 150)], &st, at: 400).map(\.body), ["Zed checked in"])
    }

    func testEventsForMyOwnHiddenFilteredAndOldPostsAreNeverBuilt() {
        func item(_ id: String, _ user: String, day: LocalDay? = nil, me: Bool = false, caption: String? = nil, kind: FeedItem.Kind = .checkin) -> FeedItem {
            var i = FeedItem(id: id, kind: kind, streakID: s1, userID: user, name: user, day: day ?? today, n: 0, unit: .day, isMe: me)
            if let caption { i.photo = SharedPhoto(userID: user, day: today, name: id, gen: 1, createdAt: t0, rev: 1, caption: caption, hasImage: nil) }
            return i
        }
        let items = [item("ok", "_mia"), item("mine", "_me", me: true), item("hidden", "_hid"), item("bad", "_bad", caption: "操你妈"),
                     item("old", "_old", day: today.adding(-3)), item("stranger", "_gone"), item("milestone", "_mia", kind: .milestone),
                     item("noted", "_noted", caption: "Hello")]
        let ev = ActivityBuilder.postEvents(items, approved: [s1: ["_me", "_mia", "_hid", "_bad", "_old", "_noted"]], streakNames: [s1: "Read"],
                                            hidden: ["_hid"], seen: [:], today: today, now: t0)
        XCTAssertEqual(Set(ev.map(\.userID)), ["_mia", "_noted"])
        XCTAssertEqual(ev.first { $0.userID == "_noted" }?.text, "Hello")
        XCTAssertTrue(ev.allSatisfy { $0.kind == .post })
    }

    // MARK: the switch matrix

    func testEachSwitchMutesOnlyItsOwnKind() {
        let all = [post("_mia", "Mia", at: 10), like(11), comment(12)]
        for (sw, expected) in [(NotifySwitches(posts: false, likes: true, comments: true), 1),
                               (NotifySwitches(posts: true, likes: false, comments: true), 2),
                               (NotifySwitches(posts: true, likes: true, comments: false), 2),
                               (NotifySwitches(posts: false, likes: false, comments: false), 0),
                               (NotifySwitches(), 2)] {
            var st = started()
            // A like and a comment on one post share a thread (one note); new posts have their own thread.
            let n = plan(all, &st, at: 300, switches: sw)
            XCTAssertEqual(n.count, expected, "\(sw)")
        }
    }

    func testTurningNewPostsOffLeavesCommentsAlone() {
        var st = started()
        let sw = NotifySwitches(posts: false, likes: true, comments: true)
        let n = plan([post("_mia", "Mia", at: 10), comment(12)], &st, at: 300, switches: sw)
        XCTAssertEqual(n.map(\.body), ["Sam commented on your post: “Nice”"])
        XCTAssertTrue(plan([post("_mia", "Mia", at: 10)], &st, at: 900, switches: NotifySwitches()).isEmpty, "turning it on later does not announce old posts")
    }

    func testTheSwitchesDefaultToOnAndPostsDoNotCountAsActivity() {
        let sw = NotifySwitches()
        XCTAssertTrue(sw.posts && sw.likes && sw.comments)
        let input = ActivityBuilder.Input(me: [:], posts: [], likes: [:], comments: [:], names: [:], streakNames: [:], approved: [:], hidden: [])
        XCTAssertTrue(ActivityBuilder.events(input).isEmpty)
    }

    // MARK: settings migration

    func defaults() -> UserDefaults {
        let d = UserDefaults(suiteName: "PostNotifyTests-\(UUID().uuidString)")!
        return d
    }

    func testTheOldSwitchMovesIntoLikesAndComments() {
        let off = defaults()
        off.set(false, forKey: NotifySwitches.oldKey)
        XCTAssertEqual(NotifySwitches.read(off), NotifySwitches(posts: true, likes: false, comments: false))
        XCTAssertNil(off.object(forKey: NotifySwitches.oldKey), "migrated once")
        let on = defaults()
        on.set(true, forKey: NotifySwitches.oldKey)
        XCTAssertEqual(NotifySwitches.read(on), NotifySwitches())
        XCTAssertEqual(NotifySwitches.read(defaults()), NotifySwitches(), "a new install: all on")
    }

    func testMigrationNeverOverwritesAChoiceAlreadyMade() {
        let d = defaults()
        d.set(false, forKey: NotifySwitches.oldKey)
        d.set(true, forKey: NotifySwitches.likesKey)
        NotifySwitches.migrate(d)
        XCTAssertEqual(NotifySwitches.read(d), NotifySwitches(posts: true, likes: true, comments: false))
    }

    // MARK: the join sort and the time under a post

    func streakWithRoster(joinedAt: Date) -> (SharedStreak, [DayResult]) {
        let tz = TimeZone.current.identifier
        let me = SharedStreakMember(memberID: AppData.meID, userID: "_me", name: "Me", habitID: UUID(), joinDay: today.adding(-5), isCreator: true, timeZoneID: tz)
        let sam = SharedStreakMember(memberID: UUID(), userID: "_sam", name: "Sam", habitID: UUID(), joinDay: today.adding(-5), timeZoneID: tz)
        var s = SharedStreak(id: s1, goal: SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: today.adding(-5), firstWeekday: 2),
                             members: [me, sam], createdDay: today.adding(-5))
        var pub = PublicShare(myUserID: "_me", ownerUserID: "_me", ownerSigningKey: Data(count: 32), joinTag: "t", joinState: .joined, myRecordName: "r")
        pub.roster = [PublicMember(userID: "_me", name: "Me", signingKey: Data(count: 32), agreementKey: Data(count: 32), state: .approved,
                                   joinedAt: t0.addingTimeInterval(-86_400 * 5), joinDay: today.adding(-5), timeZoneID: tz),
                      PublicMember(userID: "_sam", name: "Sam", signingKey: Data(count: 32), agreementKey: Data(count: 32), state: .approved,
                                   joinedAt: joinedAt, joinDay: today, timeZoneID: tz)]
        s.pub = pub
        let r = DayResult(memberID: sam.memberID, habitID: sam.habitID, day: today, status: .done, updatedAt: t0, timeZoneID: tz)
        return (s, [r])
    }

    func build(joinedAt: Date, seen: [String: Date]) -> [FeedItem] {
        let (s, r) = streakWithRoster(joinedAt: joinedAt)
        return FeedBuilder.items(.init(streaks: [s], results: r, myMarks: [:], photos: [:], hidden: [], today: today, meName: "You",
                                       rules: SharedStreakRules(), seen: seen))
    }

    func testAJoinSortsByItsRealTimeInsideTheDayLikeAPost() {
        let first = build(joinedAt: t0, seen: [:])
        let checkinID = first.first { $0.kind == .checkin }!.id
        let late = build(joinedAt: t0.addingTimeInterval(3600), seen: [checkinID: t0])
        XCTAssertEqual(late.filter { $0.day == today }.map(\.kind), [.joined, .checkin], "joined after the check-in: newer first")
        let early = build(joinedAt: t0.addingTimeInterval(-3600), seen: [checkinID: t0])
        XCTAssertEqual(early.filter { $0.day == today }.map(\.kind), [.checkin, .joined], "joined before the check-in: older, below it")
    }

    func testTheOrderDoesNotChangeWhenTimesPassOrLikesCome() {
        let checkin = FeedBuilder.postTime(build(joinedAt: t0, seen: [:]).first { $0.kind == .checkin }!, [:])
        XCTAssertEqual(checkin, .distantPast, "unknown time: no guess")
        let a = build(joinedAt: t0.addingTimeInterval(60), seen: [:])
        let b = build(joinedAt: t0.addingTimeInterval(60), seen: [:])
        XCTAssertEqual(a.map(\.id), b.map(\.id))
    }

    func testTimeUnderAPostUsesTheLocaleAndTheDeviceZone() {
        var i = FeedItem(id: "x", kind: .checkin, streakID: s1, userID: "_a", name: "A", day: today, n: 0, unit: .day, isMe: false)
        let utc = TimeZone(identifier: "UTC")!, tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let noon = Date(timeIntervalSince1970: 1_800_000_000)                   // 2027-01-15 08:00 UTC
        XCTAssertNil(FeedText.time(i, seen: [:], language: .en, timeZone: utc), "no time known: nothing shown")
        func flat(_ s: String?) -> String? { s?.replacingOccurrences(of: "\u{202F}", with: " ") }
        XCTAssertEqual(flat(FeedText.time(i, seen: ["x": noon], language: .en, timeZone: utc)), "8:00 AM")
        XCTAssertEqual(flat(FeedText.time(i, seen: ["x": noon], language: .en, timeZone: tokyo)), "5:00 PM")
        let zh = FeedText.time(i, seen: ["x": noon], language: .zhHans, timeZone: tokyo) ?? ""
        XCTAssertTrue(zh.contains("17:00") || zh.contains("下午5:00"), "zh time: \(zh)")
        i.at = noon.addingTimeInterval(3600)
        XCTAssertEqual(flat(FeedText.time(i, seen: ["x": noon], language: .en, timeZone: utc)), "9:00 AM", "its own time wins over first seen")
        XCTAssertTrue(FeedText.sentence(i, streak: "Read", time: "9:00 AM").contains("9:00 AM"), "VoiceOver reads it")
    }

    // MARK: feedback mail

    let info = Feedback.Info(version: "1.0", build: "134", os: "iOS 26.0", device: "iPhone16,2", locale: "en_US")

    func testFeedbackWithoutTheSwitchHasOnlyTheText() {
        XCTAssertEqual(Feedback.body("  Love it  ", includeInfo: false, info: info), "Love it")
        XCTAssertEqual(Feedback.subject(.idea, includeInfo: false, info: info), "Fun Streak feedback: Idea")
        let all = Feedback.body("x", includeInfo: false, info: info) + Feedback.subject(.problem, includeInfo: false, info: info)
        for leak in ["1.0", "134", "iPhone", "iOS", "en_US"] { XCTAssertFalse(all.contains(leak), leak) }
    }

    func testFeedbackWithTheSwitchAddsVersionOsModelAndLanguageOnly() {
        let body = Feedback.body("Bug", includeInfo: true, info: info)
        XCTAssertEqual(body, "Bug\n\n--\nApp: 1.0 (134)\niOS 26.0\nPhone: iPhone16,2\nLanguage: en_US")
        XCTAssertEqual(Feedback.subject(.problem, includeInfo: true, info: info), "Fun Streak feedback: Problem 1.0 (134)")
        XCTAssertEqual(Feedback.subject(.other, includeInfo: true, info: info), "Fun Streak feedback: Other 1.0 (134)")
    }

    func testFeedbackIsCutAtTheLimitAndNeverHasTheAppsData() {
        let long = String(repeating: "a", count: 3000)
        XCTAssertEqual(Feedback.clean(long).count, Feedback.maxLength)
        let real = Feedback.info()
        let body = Feedback.body("hi", includeInfo: true, info: real)
        for forbidden in ["habit", "group", "member", "record", "@"] { XCTAssertFalse(body.lowercased().contains(forbidden), forbidden) }
        XCTAssertEqual(Feedback.Kind.allCases.map(\.subjectWord), ["Idea", "Problem", "Other"])
    }
}
