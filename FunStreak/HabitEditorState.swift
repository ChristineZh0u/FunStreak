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
    @Published var selection = FamilyActivitySelection()
    /// Shown inside the editor and the Screen Time page when something could not be done.
    @Published var problem: String?
    /// "Do this with others": on Save, also create a shared streak from this habit (new habits only).
    @Published var sharedOn = false
    @Published var sharedStart = Date()

    /// Whether the current draft can be a shared streak (no sleep, daily / weekdays / every-N / weekly).
    var canShare: Bool { AppModel.canShare(schedule, sleep: sleepOn) }

    init(habit: Habit?) {
        habitID = habit?.id ?? UUID()
        guard let habit else { return }
        name = habit.name
        emoji = habit.emoji
        sleepOn = habit.sleep != nil
        sleep = habit.sleep ?? SleepSettings()
        schedule = habit.schedule
        selection = SelectionStore.load(habit.id)
    }

    /// Saves the draft and starts or stops the phone check.
    /// Returns true when the editor can close; on false, `problem` says why and the habit is already saved.
    func save(into model: AppModel) -> Bool {
        // A group's latest-bedtime rule (strictest wins, named so the person knows why).
        if sleepOn, let rule = model.bedtimeRule(for: habitID),
           !BedtimeRule.allows(bedtime: sleep.bedtimeMinutes, latest: rule.latest) {
            problem = tr("Bedtime is later than \(rule.group) allows (\(TimeText.minutes(rule.latest))).")
            return false
        }
        let habit = Habit(id: habitID,
                          name: name.trimmingCharacters(in: .whitespaces),
                          emoji: emoji.isEmpty ? "⭐️" : emoji,
                          sleep: sleepOn ? sleep : nil,
                          schedule: schedule)
        model.upsertHabit(habit)
        if sharedOn && canShare && model.sharedStreak(linkedTo: habit.id) == nil {
            model.createSharedStreak(habit: habit.id, startDay: LocalDay(sharedStart, in: model.timeZone))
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
