import FamilyControls
import Foundation

final class AppModel: ObservableObject {
    @Published private(set) var data: AppData
    private let repository: FunStreakRepository
    private let calculator: StreakCalculator
    private let nightStore: SleepNightStore
    let screenTime: ScreenTimeMonitoring
    let rules = GroupStreakRules()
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
        refresh()
    }

    private func commit(_ change: (inout AppData) -> Void) {
        change(&data)
        try? repository.save(data)
    }

    private var timeZone: TimeZone { calculator.calendar.timeZone }
    var today: Date { calculator.calendar.startOfDay(for: now()) }
    var todayKey: LocalDay { LocalDay(now(), in: timeZone) }

    /// Daily habits use today's date; sleep habits use tonight's night key (a tap at 00:20 is still last night).
    func dayKey(for habit: Habit.ID) -> LocalDay {
        self.habit(habit)?.sleep != nil ? NightKey.night(for: now(), in: timeZone) : todayKey
    }

    /// Settles sleep nights from the Screen Time store, records today's heartbeat and extends every group's ledger.
    /// Call on launch and whenever the app comes back.
    func refresh() {
        commit { d in
            for (i, r) in d.results.enumerated() where !r.settled {
                if let settled = settledSleepResult(r, in: d) { d.results[i] = settled }
            }
            let today = LocalDay(now(), in: timeZone)
            for g in d.groups.indices {
                if let m = d.groups[g].members.firstIndex(where: \.isMe) { d.groups[g].members[m].heartbeatDays.insert(today) }
                d.groups[g].ledger = rules.extendLedger(d.groups[g], results: GroupStreakRules.index(d.results),
                                                       now: now(), today: today)
            }
        }
    }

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
            for g in d.groups.indices {
                for l in d.groups[g].links.indices where d.groups[g].links[l].habitID == habit.id {
                    d.groups[g].links[l].isSleep = habit.sleep != nil
                }
            }
        }
    }

    func deleteHabit(_ id: Habit.ID) {
        commit { d in
            d.habits.removeAll { $0.id == id }
            for g in d.groups.indices { d.groups[g].links.removeAll { $0.habitID == id } }
            d.results.removeAll { $0.habitID == id }
        }
        screenTime.stopMonitoring(habitID: id)
        SelectionStore.remove(id)
    }

    func habit(_ id: Habit.ID) -> Habit? { data.habits.first { $0.id == id } }

    // MARK: Results

    private var settler: SleepSettler { SleepSettler(calendar: calculator.calendar) }

    /// The owner's sleep result once its night is settled from the Screen Time store, else nil.
    private func settledSleepResult(_ r: DayResult, in d: AppData) -> DayResult? {
        guard r.memberID == AppData.meID, r.status != .none,
              let sleep = d.habits.first(where: { $0.id == r.habitID })?.sleep else { return nil }
        let night = r.day.start(in: timeZone)
        let outcome = settler.outcome(night: night, checkedIn: true, settings: sleep,
                                      failed: nightStore.failedNights(habit: r.habitID),
                                      ended: nightStore.endedNights(habit: r.habitID), now: now())
        var settled = r
        switch outcome {
        case .failed: settled.status = .failed
        case .passed: settled.status = .passed
        case .pending, .notCheckedIn: return nil
        }
        settled.settled = true
        settled.updatedAt = now()
        return settled
    }

    /// Results with the owner's sleep nights settled live, so the screen is right before the next refresh.
    var effectiveResults: [DayResult] {
        data.results.map { r in r.settled ? r : (settledSleepResult(r, in: data) ?? r) }
    }

    private func result(habit: Habit.ID, member: UUID, day: LocalDay) -> DayResult? {
        data.results.first { $0.habitID == habit && $0.memberID == member && $0.day == day }
    }

    /// Days that count toward the streak. Sleep counts only nights settled as passed.
    func successDays(habit: Habit.ID, member: UUID = AppData.meID) -> Set<LocalDay> {
        let isSleep = self.habit(habit)?.sleep != nil
        return Set(effectiveResults.filter { r in
            r.habitID == habit && r.memberID == member && (isSleep ? r.status == .passed : r.isSuccess)
        }.map(\.day))
    }

    private func skippedDays(habit: Habit.ID, member: UUID) -> Set<LocalDay> {
        DayStreak.skippedDays(data.results.filter { $0.habitID == habit && $0.memberID == member && $0.status != .none }
            .map { ($0.day, $0.timeZoneID) })
    }

    func isCheckedInToday(habit: Habit.ID, member: UUID = AppData.meID) -> Bool {
        (result(habit: habit, member: member, day: dayKey(for: habit))?.status ?? .none) != .none
    }

    func current(habit: Habit.ID, member: UUID = AppData.meID) -> Int {
        DayStreak.current(successDays(habit: habit, member: member), today: dayKey(for: habit),
                          skipped: skippedDays(habit: habit, member: member))
    }

    func best(habit: Habit.ID, member: UUID = AppData.meID) -> Int {
        DayStreak.best(successDays(habit: habit, member: member), skipped: skippedDays(habit: habit, member: member))
    }

    /// The latest night (tonight, else last night) the owner went to bed, and how it settled.
    func sleepStatus(habit id: Habit.ID) -> SleepOutcome? {
        guard let sleep = habit(id)?.sleep else { return nil }
        let tonight = NightKey.night(for: now(), in: timeZone)
        for night in [tonight, tonight.adding(-1)] {
            let tapped = (result(habit: id, member: AppData.meID, day: night)?.status ?? .none) != .none
            let outcome = settler.outcome(night: night.start(in: timeZone), checkedIn: tapped, settings: sleep,
                                          failed: nightStore.failedNights(habit: id),
                                          ended: nightStore.endedNights(habit: id), now: now())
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

    /// Check in for today (tonight for sleep), or undo it. An undo is stored as `none` so it wins a later merge.
    func toggleToday(habit: Habit.ID, member: UUID = AppData.meID) {
        let day = dayKey(for: habit)
        let stamp = now()
        let tz = timeZone.identifier
        commit { d in
            if let i = d.results.firstIndex(where: { $0.habitID == habit && $0.memberID == member && $0.day == day }) {
                guard !d.results[i].settled else { return }   // a settled night can't be changed by a tap
                d.results[i].status = d.results[i].status == .none ? .done : .none
                d.results[i].updatedAt = stamp
                d.results[i].timeZoneID = tz
            } else {
                d.results.append(DayResult(memberID: member, habitID: habit, day: day, status: .done,
                                           updatedAt: stamp, timeZoneID: tz))
            }
        }
    }

    // MARK: Groups

    /// A local group: me plus named demo people, each linked to the chosen habits. Real members come with sync (M3+).
    @discardableResult
    func addGroup(name: String, emoji: String = "👨‍👩‍👧", habitIDs: [Habit.ID], demoMembers: [String],
                  suggestedGoal: SuggestedGoal? = nil) -> FriendGroup {
        let stamp = now()
        let day = todayKey
        let tz = timeZone.identifier
        let me = Membership(memberID: AppData.meID, name: AppData.me.name, joinedAt: stamp, joinDay: day,
                            timeZoneID: tz, heartbeatDays: [day])
        let others = demoMembers.map {
            Membership(memberID: UUID(), name: $0, joinedAt: stamp, joinDay: day, isDemo: true, timeZoneID: tz)
        }
        let people = [me] + others
        let links = people.flatMap { p in
            habitIDs.map { GroupLink(memberID: p.memberID, habitID: $0, isSleep: habit($0)?.sleep != nil, linkedDay: day) }
        }
        let group = FriendGroup(name: name, emoji: emoji, createdAt: stamp, createdDay: day, suggestedGoal: suggestedGoal,
                                members: people, links: links, isDemo: !demoMembers.isEmpty)
        commit { $0.groups.append(group) }
        return group
    }

    func deleteGroup(_ id: FriendGroup.ID) {
        commit { $0.groups.removeAll { $0.id == id } }
    }

    func group(_ id: FriendGroup.ID) -> FriendGroup? { data.groups.first { $0.id == id } }

    func flameStatus(_ group: FriendGroup) -> GroupStreakRules.FlameStatus {
        rules.flameStatus(group, results: GroupStreakRules.index(effectiveResults), now: now(), today: todayKey)
    }

    struct Standing: Identifiable {
        let member: Membership
        let current: Int
        let best: Int
        let doneToday: Bool
        var id: UUID { member.memberID }
    }

    /// Members by their top shown streak among the habits they linked here, then best streak, then name.
    func leaderboard(_ group: FriendGroup) -> [Standing] {
        group.members.filter { $0.state == .approved && $0.leftDay == nil }.map { m in
            let links = group.links(of: m.memberID).filter { $0.unlinkedDay == nil }
            let shown = links.map { link in
                GroupStreakRules.shownStreak(successDays: successDays(habit: link.habitID, member: m.memberID),
                                             today: dayKey(for: link.habitID), joinDay: m.joinDay,
                                             showHistory: link.showHistory,
                                             skipped: skippedDays(habit: link.habitID, member: m.memberID))
            }
            return Standing(member: m, current: shown.max() ?? 0,
                            best: links.map { best(habit: $0.habitID, member: m.memberID) }.max() ?? 0,
                            doneToday: !links.isEmpty && links.allSatisfy { isCheckedInToday(habit: $0.habitID, member: m.memberID) })
        }
        .sorted { ($0.current, $0.best, $1.member.name) > ($1.current, $1.best, $0.member.name) }
    }
}
