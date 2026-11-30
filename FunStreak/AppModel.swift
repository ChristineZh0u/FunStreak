import FamilyControls
import Foundation



final class AppModel: ObservableObject {
    @Published private(set) var data: AppData
    private let repository: FunStreakRepository
    private let calculator: StreakCalculator
    private let nightStore: SleepNightStore
    let screenTime: ScreenTimeMonitoring
    private let now: () -> Date

    init(repository: FunStreakRepository = JSONFileRepository.default,
         calculator: StreakCalculator = StreakCalculator(),
         nightStore: SleepNightStore = AppGroupNightStore(),
         screenTime: ScreenTimeMonitoring = DeviceActivityScreenTime(),
         now: @escaping () -> Date = Date.init) {
        self.repository = repository
        self.calculator = calculator
        self.nightStore = nightStore
        self.screenTime = screenTime
        self.now = now
        self.data = (try? repository.load()) ?? AppData()
    }

    private func commit(_ change: (inout AppData) -> Void) {
        change(&data)
        try? repository.save(data)
    }

    var today: Date { calculator.calendar.startOfDay(for: now()) }

    /// The extension writes to the App Group while the app is away; call when the app comes back.
    func refresh() { objectWillChange.send() }

    // MARK: Habits

    @discardableResult
    func addHabit(name: String, emoji: String, sleep: SleepSettings? = nil) -> Habit {
        let habit = Habit(name: name, emoji: emoji, sleep: sleep)
        commit { $0.habits.append(habit) }
        return habit
    }

    func updateHabit(_ habit: Habit) {
        commit { d in
            if let i = d.habits.firstIndex(where: { $0.id == habit.id }) { d.habits[i] = habit }
        }
    }

    /// Inserts the habit the first time, then updates it. Saving the same id twice never adds a copy.
    func upsertHabit(_ habit: Habit) {
        commit { d in
            if let i = d.habits.firstIndex(where: { $0.id == habit.id }) { d.habits[i] = habit }
            else { d.habits.append(habit) }
        }
    }

    func deleteHabit(_ id: Habit.ID) {
        commit { d in
            d.habits.removeAll { $0.id == id }
            d.groups.removeAll { $0.habitID == id }
            d.checkIns.removeAll { $0.habitID == id }
        }
        screenTime.stopMonitoring(habitID: id)
        SelectionStore.remove(id)
    }

    func habit(_ id: Habit.ID) -> Habit? { data.habits.first { $0.id == id } }

    // MARK: Check-ins

    private var settler: SleepSettler { SleepSettler(calendar: calculator.calendar) }

    /// Days the person tapped. For a Sleep habit this is "going to bed".
    private func tappedDates(habit: Habit.ID, member: Member.ID) -> [Date] {
        data.checkIns.filter { $0.habitID == habit && $0.memberID == member }.map(\.day)
    }

    /// Days that count toward the streak. A Sleep habit counts only nights settled clean in the morning.
    /// Phone use is only known for this device's owner; other members are plain taps.
    private func streakDates(habit: Habit.ID, member: Member.ID) -> [Date] {
        let tapped = tappedDates(habit: habit, member: member)
        guard member == AppData.meID, let sleep = self.habit(habit)?.sleep else { return tapped }
        return settler.passedNights(checkIns: tapped, settings: sleep, failed: nightStore.failedNights,
                                    ended: nightStore.endedNights, now: now())
    }

    func isCheckedInToday(habit: Habit.ID, member: Member.ID = AppData.meID) -> Bool {
        calculator.isCheckedIn(checkIns: tappedDates(habit: habit, member: member), on: today)
    }

    func current(habit: Habit.ID, member: Member.ID = AppData.meID) -> Int {
        calculator.currentStreak(checkIns: streakDates(habit: habit, member: member), today: today)
    }

    func best(habit: Habit.ID, member: Member.ID = AppData.meID) -> Int {
        calculator.bestStreak(checkIns: streakDates(habit: habit, member: member))
    }

    /// The latest night (tonight, else last night) the owner went to bed, and how it settled.
    func sleepStatus(habit id: Habit.ID) -> SleepOutcome? {
        guard let sleep = habit(id)?.sleep else { return nil }
        let yesterday = calculator.calendar.date(byAdding: .day, value: -1, to: today)!
        for night in [today, yesterday] {
            let tapped = tappedDates(habit: id, member: AppData.meID).contains(night)
            let outcome = settler.outcome(night: night, checkedIn: tapped, settings: sleep,
                                          failed: nightStore.failedNights, ended: nightStore.endedNights, now: now())
            if outcome != .notCheckedIn { return outcome }
        }
        return nil
    }

    /// Starts or stops the nightly Screen Time check for a habit. Returns a message when it could not start.
    func syncMonitoring(for habit: Habit, selection: FamilyActivitySelection) -> String? {
        guard let sleep = habit.sleep else {
            screenTime.stopMonitoring(habitID: habit.id)
            return nil
        }
        SelectionStore.save(selection, for: habit.id)
        guard screenTime.isAuthorized else { return tr("Screen Time access is off, so the phone check is not running.") }
        guard !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty || !selection.webDomainTokens.isEmpty
        else { return tr("Choose the apps to watch to turn the phone check on.") }
        do { try screenTime.startMonitoring(habitID: habit.id, settings: sleep, selection: selection); return nil }
        catch { return tr("Screen Time could not start. Try again on a real iPhone.") }
    }

    /// Check in for today, or undo today's check-in.
    func toggleToday(habit: Habit.ID, member: Member.ID = AppData.meID) {
        let day = today
        commit { d in
            let entry = CheckIn(habitID: habit, memberID: member, day: day)
            if d.checkIns.contains(entry) { d.checkIns.removeAll { $0 == entry } }
            else { d.checkIns.append(entry) }
        }
    }

    // MARK: Groups

    func addGroup(name: String, habitID: Habit.ID, memberNames: [String]) {
        let others = memberNames.map { Member(name: $0) }
        commit { $0.groups.append(FriendGroup(name: name, habitID: habitID, members: [AppData.me] + others)) }
    }

    func deleteGroup(_ id: FriendGroup.ID) {
        commit { $0.groups.removeAll { $0.id == id } }
    }

    func group(_ id: FriendGroup.ID) -> FriendGroup? { data.groups.first { $0.id == id } }

    struct Standing: Identifiable {
        let member: Member
        let current: Int
        let best: Int
        let doneToday: Bool
        var id: Member.ID { member.id }
    }

    /// Members sorted by current streak, then best streak, then name.
    func leaderboard(_ group: FriendGroup) -> [Standing] {
        group.members.map {
            Standing(member: $0,
                     current: current(habit: group.habitID, member: $0.id),
                     best: best(habit: group.habitID, member: $0.id),
                     doneToday: isCheckedInToday(habit: group.habitID, member: $0.id))
        }
        .sorted { ($0.current, $0.best, $1.member.name) > ($1.current, $1.best, $0.member.name) }
    }
}
