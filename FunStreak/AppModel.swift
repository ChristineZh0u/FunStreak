#if !NO_SCREEN_TIME
import FamilyControls
#endif
import Foundation

final class AppModel: ObservableObject, LocalStore {
    @Published private(set) var data: AppData
    private let repository: FunStreakRepository
    private let calculator: StreakCalculator
    private let nightStore: SleepNightStore
    let screenTime: ScreenTimeMonitoring
    let rules = GroupStreakRules()
    private let now: () -> Date

    // Sharing (M6). `backend` is nil in tests that do not need iCloud and in a build without it.
    let backend: SharingBackend?
    var sharing: GroupSharing?
    @Published var cloudStatus: CloudStatus = .unknown
    @Published var sharingBusy = false
    @Published var sharingError: String?
    var syncTask: Task<Void, Never>?
    var updatesTask: Task<Void, Never>?
    var lastSyncAt: Date?

    enum CloudStatus: Equatable { case unknown, available, noAccount, restricted, unavailable }

    init(repository: FunStreakRepository = JSONFileRepository.default,
         calculator: StreakCalculator = StreakCalculator(),
         nightStore: SleepNightStore = AppGroupNightStore(),
         screenTime: ScreenTimeMonitoring = DeviceActivityScreenTime(),
         now: @escaping () -> Date = Date.init,
         backend: SharingBackend? = nil) {
        self.backend = backend
        self.repository = repository
        self.calculator = calculator
        self.nightStore = nightStore
        self.screenTime = screenTime
        self.now = now
        // If the file cannot be read (I/O error, or file protection while the phone is locked), do NOT start from an
        // empty AppData and overwrite the real file. Stay read-only until a later load works (review point 31).
        do {
            self.data = try repository.load()
        } catch {
            self.data = AppData()
            self.loadFailed = true
        }
        refresh()
        startSharing()
    }

    /// True when the on-disk data could not be read. While set, nothing is saved, so the real file is never clobbered.
    private(set) var loadFailed = false

    func commit(_ change: (inout AppData) -> Void) {
        change(&data)
        guard !loadFailed else { return }
        try? repository.save(data)
    }

    /// Retries reading the file (call when the app becomes active). Clears `loadFailed` on success.
    func retryLoadIfNeeded() {
        guard loadFailed, let reloaded = try? repository.load() else { return }
        data = reloaded
        loadFailed = false
        refresh()
    }

    private var timeZone: TimeZone { calculator.calendar.timeZone }
    var today: Date { calculator.calendar.startOfDay(for: now()) }
    var todayKey: LocalDay { LocalDay(now(), in: timeZone) }
    var currentTime: Date { now() }

    /// Daily habits use today's date; sleep habits use tonight's night key (a tap at 00:20 is still last night).
    /// `sleep` is given for another person's habit, which is not in my own habit list.
    func dayKey(for habit: Habit.ID, sleep: Bool? = nil) -> LocalDay {
        (sleep ?? (self.habit(habit)?.sleep != nil)) ? NightKey.night(for: now(), in: timeZone) : todayKey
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
    func successDays(habit: Habit.ID, member: UUID = AppData.meID, sleep: Bool? = nil) -> Set<LocalDay> {
        let isSleep = sleep ?? (self.habit(habit)?.sleep != nil)
        return Set(effectiveResults.filter { r in
            r.habitID == habit && r.memberID == member && (isSleep ? r.status == .passed : r.isSuccess)
        }.map(\.day))
    }

    private func skippedDays(habit: Habit.ID, member: UUID) -> Set<LocalDay> {
        DayStreak.skippedDays(data.results.filter { $0.habitID == habit && $0.memberID == member && $0.status != .none }
            .map { ($0.day, $0.timeZoneID) })
    }

    func isCheckedInToday(habit: Habit.ID, member: UUID = AppData.meID, sleep: Bool? = nil) -> Bool {
        (result(habit: habit, member: member, day: dayKey(for: habit, sleep: sleep))?.status ?? .none) != .none
    }

    func current(habit: Habit.ID, member: UUID = AppData.meID, sleep: Bool? = nil) -> Int {
        DayStreak.current(successDays(habit: habit, member: member, sleep: sleep), today: dayKey(for: habit, sleep: sleep),
                          skipped: skippedDays(habit: habit, member: member))
    }

    func best(habit: Habit.ID, member: UUID = AppData.meID, sleep: Bool? = nil) -> Int {
        DayStreak.best(successDays(habit: habit, member: member, sleep: sleep), skipped: skippedDays(habit: habit, member: member))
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
        // A real person checks in on their own phone. Only mine and pretend people's can be changed here.
        let isRealOther = member != AppData.meID && data.groups.contains { g in
            g.members.contains { $0.memberID == member && !$0.isDemo }
        }
        if isRealOther { return }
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
            // A check-in means that person's app was used today (heartbeat, D1).
            let today = LocalDay(stamp, in: timeZone)
            for g in d.groups.indices {
                if let m = d.groups[g].members.firstIndex(where: { $0.memberID == member }) {
                    d.groups[g].members[m].heartbeatDays.insert(today)
                }
            }
        }
        scheduleSharingSync()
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
            Membership(memberID: UUID(), name: $0, joinedAt: stamp, joinDay: day, isDemo: true, timeZoneID: tz, heartbeatDays: [day])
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
        if group(id)?.remote != nil {          // a shared group is left properly, not just hidden
            Task { @MainActor in await leaveGroup(id) }
            return
        }
        commit { $0.groups.removeAll { $0.id == id } }
    }

    private func editGroup(_ id: FriendGroup.ID, _ change: (inout FriendGroup) -> Void) {
        commit { d in
            if let i = d.groups.firstIndex(where: { $0.id == id }) { change(&d.groups[i]) }
        }
    }

    /// A pretend join request, so the approval step can be tried before sync exists.
    func addPendingDemoMember(group id: FriendGroup.ID, name: String) {
        let m = Membership(memberID: UUID(), name: name, joinedAt: now(), joinDay: todayKey, state: .pending,
                           isDemo: true, timeZoneID: timeZone.identifier, heartbeatDays: [todayKey])
        editGroup(id) { $0.members.append(m) }
    }

    /// Allow: the person is in from now and counts from their next full day (D2). Their habits are the group's
    /// suggested goal if there is one, otherwise the same habits I linked (pretend people only).
    func approve(group id: FriendGroup.ID, member: UUID) {
        if vote(group: id, member: member, allow: true) { return }
        let day = todayKey
        editGroup(id) { g in
            guard let i = g.members.firstIndex(where: { $0.memberID == member && $0.state == .pending }) else { return }
            g.members[i].state = .approved
            g.members[i].joinedAt = now()
            g.members[i].joinDay = day
            let mine = g.links(of: AppData.meID).filter { $0.unlinkedDay == nil }
            g.links += mine.map { GroupLink(memberID: member, habitID: $0.habitID, isSleep: $0.isSleep, linkedDay: day) }
        }
    }

    func decline(group id: FriendGroup.ID, member: UUID) {
        if vote(group: id, member: member, allow: false) { return }
        editGroup(id) { $0.members.removeAll { $0.memberID == member && $0.state == .pending } }
    }

    func isLinked(group: FriendGroup, habit: Habit.ID) -> Bool {
        group.links.contains { $0.memberID == AppData.meID && $0.habitID == habit && $0.unlinkedDay == nil }
    }

    /// Links or unlinks one of my habits. A new link counts from tomorrow; an unlink stops it from tomorrow.
    func setLinked(group id: FriendGroup.ID, habit: Habit.ID, _ on: Bool) {
        let day = todayKey
        let isSleep = self.habit(habit)?.sleep != nil
        editGroup(id) { g in
            let open = g.links.firstIndex { $0.memberID == AppData.meID && $0.habitID == habit && $0.unlinkedDay == nil }
            if on, open == nil {
                g.links.append(GroupLink(memberID: AppData.meID, habitID: habit, isSleep: isSleep, linkedDay: day))
            } else if !on, let open {
                // Linked and unlinked on the same day: it never counted, so drop it.
                if g.links[open].linkedDay == day { g.links.remove(at: open) } else { g.links[open].unlinkedDay = day }
            }
        }
        scheduleSharingSync()
    }

    func setPrivacy(group id: FriendGroup.ID, habit: Habit.ID, showHistory: Bool, showBedtime: Bool) {
        editGroup(id) { g in
            for i in g.links.indices where g.links[i].memberID == AppData.meID && g.links[i].habitID == habit {
                g.links[i].showHistory = showHistory
                g.links[i].showBedtime = showBedtime
            }
        }
        scheduleSharingSync()
    }

    /// One tap: makes the group's suggested goal one of my habits and links it.
    @discardableResult
    func addSuggestedHabit(group id: FriendGroup.ID) -> Habit? {
        guard let goal = group(id)?.suggestedGoal else { return nil }
        #if NO_SCREEN_TIME
        let sleep: SleepSettings? = nil   // the phone check is not in this build, so the goal becomes a plain daily habit
        #else
        let sleep = goal.latestBedtimeMinutes.map { latest in
            var s = SleepSettings()
            if !BedtimeRule.allows(bedtime: s.bedtimeMinutes, latest: latest) { s.bedtimeMinutes = latest }
            return s
        }
        #endif
        let habit = addHabit(name: goal.name, emoji: goal.emoji, sleep: sleep)
        setLinked(group: id, habit: habit.id, true)
        return habit
    }

    /// The strictest latest-bedtime rule among the groups this habit is linked to, and the group that set it (Q8).
    func bedtimeRule(for habit: Habit.ID) -> (group: String, latest: Int)? {
        BedtimeRule.strictest(data.groups.compactMap { g in
            guard isLinked(group: g, habit: habit), let latest = g.suggestedGoal?.latestBedtimeMinutes else { return nil }
            return (group: g.name, latest: latest)
        })
    }

    func myMembership(_ group: FriendGroup) -> Membership? { group.members.first(where: \.isMe) }

    func isInactive(_ member: Membership) -> Bool { rules.isInactive(member, day: todayKey) }

    /// Today's state of one member's habit, for the small chips on the group screen.
    enum ChipState { case done, waiting, failed, notYet }

    func chipState(habit: Habit.ID, member: UUID, sleep: Bool? = nil) -> ChipState {
        let isSleep = sleep ?? (self.habit(habit)?.sleep != nil)
        let day = dayKey(for: habit, sleep: isSleep)
        guard let r = effectiveResults.first(where: { $0.habitID == habit && $0.memberID == member && $0.day == day }) else { return .notYet }
        switch r.status {
        case .none: return .notYet
        case .failed: return .failed
        case .passed: return .done
        case .done: return isSleep ? .waiting : .done
        }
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
                GroupStreakRules.shownStreak(successDays: successDays(habit: link.habitID, member: m.memberID, sleep: link.isSleep),
                                             today: dayKey(for: link.habitID, sleep: link.isSleep), joinDay: m.joinDay,
                                             showHistory: link.showHistory,
                                             skipped: skippedDays(habit: link.habitID, member: m.memberID))
            }
            return Standing(member: m, current: shown.max() ?? 0,
                            best: links.map { best(habit: $0.habitID, member: m.memberID, sleep: $0.isSleep) }.max() ?? 0,
                            doneToday: !links.isEmpty && links.allSatisfy { isCheckedInToday(habit: $0.habitID, member: m.memberID, sleep: $0.isSleep) })
        }
        .sorted { ($0.current, $0.best, $1.member.name) > ($1.current, $1.best, $0.member.name) }
    }
}
