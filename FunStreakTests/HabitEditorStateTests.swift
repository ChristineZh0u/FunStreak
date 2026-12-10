#if !NO_SCREEN_TIME
import FamilyControls
#endif
import XCTest
@testable import FunStreak

private struct FailingScreenTime: ScreenTimeMonitoring {
    struct Denied: Error {}
    var isAuthorized: Bool { false }
    func requestAuthorization() async throws { throw Denied() }
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {}
    func stopMonitoring(habitID: Habit.ID) {}
}

private struct DeniedScreenTime: ScreenTimeMonitoring {
    var isAuthorized: Bool { false }
    var isDenied: Bool { true }
    func requestAuthorization() async throws { throw FailingScreenTime.Denied() }
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {}
    func stopMonitoring(habitID: Habit.ID) {}
}

private struct GrantingScreenTime: ScreenTimeMonitoring {
    var isAuthorized: Bool { true }
    func requestAuthorization() async throws {}
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {}
    func stopMonitoring(habitID: Habit.ID) {}
}

private struct HangingScreenTime: ScreenTimeMonitoring {
    var isAuthorized: Bool { false }
    func requestAuthorization() async throws { try await Task.sleep(for: .seconds(3600)) }
    func startMonitoring(habitID: Habit.ID, settings: SleepSettings, selection: FamilyActivitySelection) throws {}
    func stopMonitoring(habitID: Habit.ID) {}
}

@MainActor
final class HabitEditorStateTests: XCTestCase {
    /// User report "I can't put Chinese in the name": a Chinese name is saved as typed, and a shared streak keeps it
    /// whole (the 40 cap counts characters, so 41 Chinese characters keep 40, never a broken half).
    func testAChineseNameIsSavedAndSharedWhole() {
        let model = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime())
        let draft = HabitEditorState(habit: nil)
        draft.name = " 每天读书 "
        draft.emoji = "📖"
        draft.sharedOn = true
        XCTAssertTrue(draft.save(into: model))
        XCTAssertEqual(model.data.habits.map(\.name), ["每天读书"])
        XCTAssertEqual(model.data.sharedStreaks.map(\.goal.name), ["每天读书"])
        let long = String(repeating: "读", count: 41)
        XCTAssertEqual(Limits.clean(long, max: 40), String(repeating: "读", count: 40))
    }

    private func filledDraft() -> HabitEditorState {
        let draft = HabitEditorState(habit: nil)
        draft.name = "Early bird"
        draft.emoji = "😴"
        draft.sleepOn = true
        draft.sleep = SleepSettings(bedtimeMinutes: 22 * 60 + 30, wakeMinutes: 6 * 60, thresholdMinutes: 5)
        return draft
    }

    func testDraftIsKeptWhenAccessFails() async {
        let draft = filledDraft()
        let ok = await draft.requestAccess(using: FailingScreenTime())
        XCTAssertFalse(ok)
        XCTAssertNotNil(draft.problem)
        XCTAssertEqual(draft.name, "Early bird")
        XCTAssertEqual(draft.emoji, "😴")
        XCTAssertTrue(draft.sleepOn)
        XCTAssertEqual(draft.sleep, SleepSettings(bedtimeMinutes: 22 * 60 + 30, wakeMinutes: 6 * 60, thresholdMinutes: 5))
    }

    func testHangingRequestGivesUpAndKeepsDraft() async {
        let draft = filledDraft()
        let ok = await draft.requestAccess(using: HangingScreenTime(), timeout: .milliseconds(200))
        XCTAssertFalse(ok)
        XCTAssertNotNil(draft.problem)
        XCTAssertEqual(draft.name, "Early bird")
    }

    func testSavingTwiceAfterScreenTimeFailureAddsOneHabit() {
        let model = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: FailingScreenTime())
        let draft = filledDraft()
        XCTAssertFalse(draft.save(into: model))   // phone check cannot start, page stays open
        XCTAssertNotNil(draft.problem)
        draft.name = "Early bird 2"
        XCTAssertFalse(draft.save(into: model))   // second Save
        XCTAssertEqual(model.data.habits.count, 1)
        XCTAssertEqual(model.data.habits.first?.id, draft.habitID)
        XCTAssertEqual(model.data.habits.first?.name, "Early bird 2")
    }

    func testSavingAnExistingHabitKeepsItsID() {
        let model = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: NoScreenTime())
        let habit = model.addHabit(name: "Run", emoji: "🏃")
        let draft = HabitEditorState(habit: habit)
        draft.name = "Run far"
        XCTAssertTrue(draft.save(into: model))
        XCTAssertEqual(model.data.habits.map(\.id), [habit.id])
        XCTAssertEqual(model.data.habits.first?.name, "Run far")
    }

    func testAccessGrantedClearsTheProblem() async {
        let draft = filledDraft()
        draft.problem = "old"
        let ok = await draft.requestAccess(using: GrantingScreenTime())
        XCTAssertTrue(ok)
        XCTAssertNil(draft.problem)
        XCTAssertEqual(draft.name, "Early bird")
    }

    func testFailureMessageIsTranslated() async {
        let key = L10n.storageKey
        let saved = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set("zh-Hans", forKey: key)
        let draft = filledDraft()
        _ = await draft.requestAccess(using: FailingScreenTime())
        XCTAssertEqual(draft.problem, "没有获得屏幕使用时间权限。这需要真实的 iPhone，你可以在“设置”App 中更改。")
    }

    /// Screen Time is optional: with access denied (or taken away later) the sleep habit is still saved and still counts.
    func testADeniedScreenTimeStillSavesTheSleepHabit() {
        let model = AppModel(repository: InMemoryRepository(), nightStore: InMemoryNightStore(), screenTime: DeniedScreenTime())
        XCTAssertTrue(model.screenTime.isDenied)
        XCTAssertFalse(NoScreenTime().isDenied, "the default is not denied")
        let draft = filledDraft()
        XCTAssertFalse(draft.save(into: model), "the page tells the person the phone check is off")
        XCTAssertEqual(draft.problem, tr("Screen Time access is off, so the phone check is not running."))
        XCTAssertEqual(model.data.habits.map(\.name), ["Early bird"], "the habit itself is saved")
        XCTAssertNotNil(model.data.habits.first?.sleep)
    }
}
