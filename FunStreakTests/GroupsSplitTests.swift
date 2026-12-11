import XCTest
@testable import FunStreak

/// docs/GROUPS_VS_PERSONAL_DESIGN.md (Option 3 + nudge): the Personal | Groups split on Today and the nudge rules.
@MainActor
final class GroupsSplitTests: XCTestCase {
    private func model() -> AppModel {
        AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime())
    }

    // MARK: the split

    func testEachHabitIsInExactlyOneList() {
        let m = model()
        let water = m.addHabit(name: "Water", emoji: "💧")
        let read = m.addHabit(name: "Read", emoji: "📖")
        XCTAssertNotNil(m.createSharedStreak(habit: read.id, startDay: m.todayKey))
        let personal = TodayViewModel(m, mode: .personal).modeHabits.map(\.id)
        let groups = TodayViewModel(m, mode: .groups).modeHabits.map(\.id)
        XCTAssertEqual(personal, [water.id])
        XCTAssertEqual(groups, [read.id])
        XCTAssertEqual(TodayViewModel(m).modeHabits.count, 2, "no mode: every habit (older callers)")
        XCTAssertTrue(TodayViewModel(m).hasPersonalHabits)
        XCTAssertTrue(TodayViewModel(m).hasGroups)
    }

    func testAHabitWhoseGroupEndedOrWasLeftIsPersonalAgain() {
        let m = model()
        let read = m.addHabit(name: "Read", emoji: "📖")
        let s = m.createSharedStreak(habit: read.id, startDay: m.todayKey)!
        m.commit { d in if let i = d.sharedStreaks.firstIndex(where: { $0.id == s.id }) { d.sharedStreaks[i].endedDay = m.todayKey } }
        XCTAssertEqual(TodayViewModel(m, mode: .personal).modeHabits.map(\.id), [read.id])
        XCTAssertTrue(TodayViewModel(m, mode: .groups).modeHabits.isEmpty)
    }

    func testTheHeroAndCountsFollowTheSwitch() {
        let m = model()
        let water = m.addHabit(name: "Water", emoji: "💧")
        let read = m.addHabit(name: "Read", emoji: "📖")
        _ = m.createSharedStreak(habit: read.id, startDay: m.todayKey)
        m.toggleToday(habit: water.id)
        let personal = TodayViewModel(m, mode: .personal)
        XCTAssertEqual(personal.todayCounts.habits, 1)
        XCTAssertEqual(personal.todayCounts.toGo, 0, "all personal habits done")
        if case .streak(let id, _, _, _, _, _, _) = personal.hero { XCTAssertEqual(id, water.id) } else { XCTFail("no hero") }
        let groups = TodayViewModel(m, mode: .groups)
        XCTAssertEqual(groups.todayCounts.toGo, 1, "the group habit is still to do")
        XCTAssertEqual(groups.hero, .none, "no group streak yet")
    }

    func testTheDefaultSwitchPosition() {
        XCTAssertEqual(TodayViewModel.defaultMode(hasPersonal: true, hasGroups: true), .personal)
        XCTAssertEqual(TodayViewModel.defaultMode(hasPersonal: false, hasGroups: true), .groups)
        XCTAssertEqual(TodayViewModel.defaultMode(hasPersonal: false, hasGroups: false), .personal)
    }

    func testANewGroupStreakFromTheEditorOpensUnderGroups() {
        let m = model()
        let draft = HabitEditorState(habit: nil)
        draft.name = "Read Together"
        draft.sharedOn = true
        XCTAssertTrue(draft.save(into: m))
        XCTAssertEqual(m.data.sharedStreaks.count, 1)
        XCTAssertEqual(m.openSharedID, m.data.sharedStreaks.first?.id, "Today opens the new group (and switches to Groups)")
        XCTAssertTrue(TodayViewModel(m, mode: .personal).modeHabits.isEmpty)
    }

    // MARK: nudges

    func testNudgesKeepTheLaterDayAndOnlyTodayAndYesterday() {
        let today = LocalDay(year: 2026, month: 12, day: 11)
        let merged = PublicStreakSync.mergeNudges(["_mia": today.adding(-1)], ["_mia": today, "_kai": today.adding(-3)])
        XCTAssertEqual(merged["_mia"], today)
        let pruned = PublicStreakSync.pruneNudges(merged.merging(["_sam": today.adding(1)]) { a, _ in a }, today: today)
        XCTAssertEqual(Set(pruned.keys), ["_mia"], "old and future days go")
    }

    func testAnOlderLikesRecordWithoutNudgesStillOpens() throws {
        let old = Data(#"{"streakID":"x","signingKey":"AAAA","likes":{}}"#.utf8)
        let p = try JSONDecoder().decode(ReactionsPayload.self, from: old)
        XCTAssertNil(p.nudges)
        let withNudges = ReactionsPayload(streakID: "x", signingKey: Data(), likes: [:], nudges: ["_me": LocalDay(year: 2026, month: 12, day: 11)])
        let back = try JSONDecoder().decode(ReactionsPayload.self, from: JSONEncoder().encode(withNudges))
        XCTAssertEqual(back.nudges?["_me"], LocalDay(year: 2026, month: 12, day: 11))
    }

    func testTheNudgeSwitchAndTheWords() {
        let english = ActivityNotifier.Text(tr: { L10n.string($0, language: .en) })
        let s1 = UUID(), t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func nudge(_ u: String, _ name: String) -> ActivityEvent {
            ActivityEvent(id: "nudge|\(s1)|\(u)|d", kind: .nudge, streakID: s1, item: "nudge", userID: u, name: name, text: nil,
                          at: t0, streakName: "Read", ownerName: "")
        }
        var st = ActivityNotifier.State()
        _ = ActivityNotifier.plan(events: [], state: &st, now: t0, enabled: true, appActive: false, text: english)
        let n = ActivityNotifier.plan(events: [nudge("_mia", "Mia")], state: &st, now: t0.addingTimeInterval(300), enabled: true,
                                      appActive: false, text: english)
        XCTAssertEqual(n.map(\.body), ["Mia nudged you to check in"])
        XCTAssertEqual(n.first?.title, "Read")
        XCTAssertTrue(ActivityNotifier.plan(events: [nudge("_mia", "Mia")], state: &st, now: t0.addingTimeInterval(600), enabled: true,
                                            appActive: false, text: english).isEmpty, "once")
        var off = ActivityNotifier.State()
        _ = ActivityNotifier.plan(events: [], state: &off, now: t0, enabled: true, appActive: false, text: english)
        XCTAssertTrue(ActivityNotifier.plan(events: [nudge("_kai", "Kai")], state: &off, now: t0.addingTimeInterval(300), enabled: true,
                                            appActive: false, switches: NotifySwitches(nudges: false), text: english).isEmpty)
        XCTAssertTrue(NotifySwitches().nudges, "on by default")
    }

    func testAnOlderPublicShareLoadsWithNoNudges() throws {
        let pub = PublicShare(myUserID: "_me", ownerUserID: "_me", ownerSigningKey: Data(count: 32), joinTag: "t", joinState: .joined, myRecordName: "r")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pub)) as! [String: Any]
        json.removeValue(forKey: "myNudges")
        let back = try JSONDecoder().decode(PublicShare.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(back.myNudges.isEmpty)
    }
}
