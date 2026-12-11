#if !NO_SCREEN_TIME
import FamilyControls
#endif
import Foundation

/// The habit editor's draft. Lives only in the editor until Save, so nothing outside can reset it.
@MainActor
final class HabitEditorState: ObservableObject {
    /// One id for the whole editing session, so a second Save updates instead of adding a copy.
    let habitID: Habit.ID
    @Published var name = ""
    @Published var emoji = "💪"
    @Published var sleepOn = false
    @Published var sleep = SleepSettings()
    @Published var schedule: Schedule = .daily
    /// A Screen Time limit habit (docs/SCREEN_LIMIT_PLAN.md). Never together with a sleep habit.
    @Published var limitOn = false
    @Published var limit = ScreenLimitSettings()
    @Published var selection = FamilyActivitySelection(includeEntireCategory: true)
    /// Shown inside the editor and the Screen Time page when something could not be done.
    @Published var problem: String?
    /// "Do this with others": on Save, also create a shared streak from this habit (new habits only).
    @Published var sharedOn = false
    @Published var sharedStart = Date()

    /// Whether the current draft can be a shared streak (no sleep, daily / weekdays / every-N / weekly).
    var canShare: Bool { AppModel.canShare(schedule, sleep: sleepOn || limitOn) }

    init(habit: Habit?) {
        habitID = habit?.id ?? UUID()
        guard let habit else { return }
        name = habit.name
        emoji = habit.emoji
        sleepOn = habit.sleep != nil
        sleep = habit.sleep ?? SleepSettings()
        limitOn = habit.screenLimit != nil
        limit = habit.screenLimit ?? ScreenLimitSettings()
        schedule = habit.schedule
        selection = SelectionStore.load(habit.id)
    }

    /// Saves the draft and starts or stops the phone check.
    /// Returns true when the editor can close; on false, `problem` says why and the habit is already saved.
    func save(into model: AppModel) -> Bool {
        let habit = Habit(id: habitID,
                          name: name.trimmingCharacters(in: .whitespaces),
                          emoji: emoji.isEmpty ? "⭐️" : emoji,
                          sleep: sleepOn && !limitOn ? sleep : nil,
                          schedule: limitOn ? .daily : schedule,
                          screenLimit: limitOn ? limit : nil)
        model.upsertHabit(habit)
        if sharedOn && canShare && model.sharedStreak(linkedTo: habit.id) == nil {
            model.createSharedStreak(habit: habit.id, startDay: model.pickedDay(sharedStart))
        }
        problem = model.syncMonitoring(for: habit, selection: selection)
        return problem == nil
    }

    /// Asks for Screen Time access. Returns true when the picker can be shown.
    /// A failure only sets `problem`; the draft is never touched.
    func requestAccess(using screenTime: ScreenTimeMonitoring, timeout: Duration = .seconds(20)) async -> Bool {
        // In the Simulator the request can hang with no answer, so give up after `timeout`.
        let answered: Bool = await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            Task { @MainActor in
                do { try await screenTime.requestAuthorization(); once.resume(true) } catch { once.resume(false) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(false)
            }
        }
        guard answered, screenTime.isAuthorized else {
            problem = tr("Screen Time access was not granted. It needs a real iPhone, and you can change it in the Settings app.")
            return false
        }
        problem = nil
        return true
    }
}

/// Resumes a continuation with the first answer only. Only touched from main-actor tasks.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Bool, Never>?
    init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
    func resume(_ value: Bool) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
