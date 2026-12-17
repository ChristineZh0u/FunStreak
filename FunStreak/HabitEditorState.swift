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
    var canShare: Bool { AppModel.canShare(schedule, limit: limitOn) }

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
        // A habit in a shared streak must keep matching it: it cannot become a Screen Time limit habit or change schedule.
        // Sleep on or off is fine (each member keeps their own bedtime).
        let linkedAll = model.sharedStreaks(linkedTo: habitID)
        if !linkedAll.isEmpty {
            if limitOn { problem = tr("This habit is in a shared streak, so it can't be a Screen Time limit habit."); return false }
            // Only a schedule the person changed is checked: an old link that never matched exactly must not lock the
            // habit (its own bedtime and wake time are always editable). Every group it counts for must still match.
            let probe = Habit(id: habitID, name: name, emoji: emoji, schedule: schedule)
            if schedule != model.habit(habitID)?.schedule, linkedAll.contains(where: { !SharedStreakPeriods.isCompatible(probe, $0.goal) }) {
                problem = tr("This habit is in a shared streak, so its schedule must stay the same as the streak's."); return false
            }
        }
        let wasSleep = model.habit(habitID)?.sleep != nil
        let isNew = model.habit(habitID) == nil
        let habit = Habit(id: habitID,
                          name: name.trimmingCharacters(in: .whitespaces),
                          emoji: emoji.isEmpty ? "⭐️" : emoji,
                          sleep: sleepOn && !limitOn ? sleep : nil,
                          schedule: limitOn ? .daily : schedule,
                          screenLimit: limitOn ? limit : nil)
        model.upsertHabit(habit)
        // Turning sleep on for an old habit: only nights from now on are judged; its old days stay as they are.
        if habit.sleep != nil && !wasSleep { model.markSleepStart(habit.id) }
        if sharedOn && canShare && model.sharedStreak(linkedTo: habit.id) == nil,
           let s = model.createSharedStreak(habit: habit.id, startDay: model.pickedDay(sharedStart)) {
            model.openSharedID = s.id                    // Today switches to Groups and opens it, with "Invite people"
        }
        else if isNew && model.sharedStreak(linkedTo: habit.id) == nil { model.openHabitID = habit.id }
        problem = model.syncMonitoring(for: habit, selection: selection)
        // A sleep habit's phone check is optional: no access or no apps chosen yet never keeps the editor open. The bedtime
        // and wake time are saved, and the Sleep section and the Today card say the check is off.
        if habit.sleep != nil { problem = nil }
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
