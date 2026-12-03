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
    var rules = GroupStreakRules()
    private let now: () -> Date

    // Sharing (M6). `backend` is nil in tests that do not need iCloud and in a build without it.
    let backend: SharingBackend?
    var sharing: GroupSharing?
    /// The iCloud side of shared streaks (nil without a backend).
    var sharedSharing: SharedStreakSharing?
    /// An accepted shared-streak invitation waiting for the join sheet (pick or create the habit to link).
    @Published var pendingSharedJoin: PendingSharedJoin?
    @Published var cloudStatus: CloudStatus = .unknown
    @Published var sharingBusy = false
    @Published var sharingError: String?
    /// A group the Today screen should open (set after an invitation is accepted, also on a cold launch).
    @Published var openGroupID: UUID?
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
        self.rules.firstWeekday = calculator.calendar.firstWeekday
        // If the file cannot be read (I/O error, or file protection while the phone is locked), do NOT start from an
        // empty AppData and overwrite the real file. Stay read-only until a later load works (review point 31).
        do {
            self.data = try repository.load()
            // Invite-only (§19): a request still waiting at an old public door is dropped. Its owner deletes the door.
            self.data.groups.removeAll { $0.remote?.role == .joiner && $0.remote?.doorZone != nil }
        } catch {
            self.data = AppData()
            self.loadFailed = true
        }
        // A member's excused or saved day is "not counted" for the group that day (set after `data` exists).
        self.rules.notCounted = { [weak self] member, habit, day in
            guard let self else { return false }
            if member == AppData.meID {
                if (self.data.savedDays[habit.uuidString] ?? []).contains(day) { return true }
                return ExceptionRules.excusedDays(self.data.exceptions, habit: habit).contains(day)
            }
            // A peer's day kept by a save, or covered by their approved break (both imported, validated), makes them
            // not counted that group day.
            if self.data.results.contains(where: { $0.memberID == member && $0.habitID == habit && $0.day == day && $0.saved }) {
                return true
            }
            return self.data.exceptions.contains { $0.ownerID == member && $0.habitID == habit && $0.state == .approved && $0.covers(day) }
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

    var timeZone: TimeZone { calculator.calendar.timeZone }
    var calendar: Calendar { calculator.calendar }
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
        // Streak saves: mark pre-feature streaks as earned once (no backfill), then settle each habit's ledger.
        initializeSavesIfNeeded()
        for habit in data.habits { recomputeEarnedSaves(habit: habit.id) }
        settleSharedLedgers()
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
                for l in d.groups[g].links.indices where d.groups[g].links[l].habitID == habit.id
                    && d.groups[g].links[l].memberID == AppData.meID {
                    d.groups[g].links[l].isSleep = habit.sleep != nil
                    d.groups[g].links[l].schedule = habit.schedule   // schedule change applies from the next day; past days keep their own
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
              let habit = d.habits.first(where: { $0.id == r.habitID }), let sleep = habit.sleep else { return nil }
        // The Screen Time check only runs on due nights. A tap on a non-due night stays a plain success (bonus).
        guard habit.schedule.isDue(r.day) else { return nil }
        let night = r.day.start(in: timeZone)
        let outcome = settler.outcome(night: night, checkedIn: true, settings: sleep,
                                      failed: nightStore.failedNights(habit: r.habitID),
                                      ended: nightStore.endedNights(habit: r.habitID), now: now())
        var settled = r
        switch outcome {
        // An excused night is never a miss: the exception covers the Screen Time check too.
        case .failed: settled.status = nightIsExcused(habit: r.habitID, night: r.day) ? .passed : .failed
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
        var skipped = DayStreak.skippedDays(data.results.filter { $0.habitID == habit && $0.memberID == member && $0.status != .none }
            .map { ($0.day, $0.timeZoneID) })
        // An approved excused day — or a day kept by a streak save — neither breaks the streak nor adds to it, so it
        // is treated like a date-line gap.
        if member == AppData.meID {
            skipped.formUnion(ExceptionRules.excusedDays(data.exceptions, habit: habit))
            skipped.formUnion(savedDaysSet(habit))
        }
        return skipped
    }

    func isCheckedInToday(habit: Habit.ID, member: UUID = AppData.meID, sleep: Bool? = nil) -> Bool {
        (result(habit: habit, member: member, day: dayKey(for: habit, sleep: sleep))?.status ?? .none) != .none
    }

    /// The schedule of one of my habits. Another person's linked schedule comes from the group link.
    func schedule(of habit: Habit.ID) -> Schedule { self.habit(habit)?.schedule ?? .daily }

    /// The calendar's first weekday (1=Sun ... 7=Sat), for times-per-week week boundaries.
    var firstWeekday: Int { calculator.calendar.firstWeekday }

    func current(habit: Habit.ID, member: UUID = AppData.meID, sleep: Bool? = nil) -> Int {
        current(habit: habit, member: member, sleep: sleep, schedule: schedule(of: habit))
    }

    func best(habit: Habit.ID, member: UUID = AppData.meID, sleep: Bool? = nil) -> Int {
        best(habit: habit, member: member, sleep: sleep, schedule: schedule(of: habit))
    }

    /// Streak with an explicit schedule (so a group peer's own schedule, from the link, can be used).
    func current(habit: Habit.ID, member: UUID, sleep: Bool?, schedule sch: Schedule) -> Int {
        let success = successDays(habit: habit, member: member, sleep: sleep)
        let today = dayKey(for: habit, sleep: sleep)
        if case .timesPerPeriod(let p, let target) = sch {
            return ScheduleStreak.periods(p, target: target, success: success, today: today, firstWeekday: firstWeekday,
                                          firstDay: success.min(), excused: excusedDaysFor(habit, member: member),
                                          saved: savedDaysFor(habit, member: member))
        }
        return ScheduleStreak.dayBased(sch, success: success, today: today, firstDay: success.min(),
                                       skipped: skippedDays(habit: habit, member: member))
    }

    func best(habit: Habit.ID, member: UUID, sleep: Bool?, schedule sch: Schedule) -> Int {
        let success = successDays(habit: habit, member: member, sleep: sleep)
        let today = dayKey(for: habit, sleep: sleep)
        if case .timesPerPeriod(let p, let target) = sch {
            return ScheduleStreak.periodsBest(p, target: target, success: success, today: today, firstWeekday: firstWeekday,
                                              firstDay: success.min(), excused: excusedDaysFor(habit, member: member),
                                              saved: savedDaysFor(habit, member: member))
        }
        return ScheduleStreak.dayBasedBest(sch, success: success, today: today, firstDay: success.min(),
                                           skipped: skippedDays(habit: habit, member: member))
    }

    /// Excused days for a habit (mine only): they discount a period's target. Others' excuses are not local.
    private func excusedDaysFor(_ habit: Habit.ID, member: UUID) -> Set<LocalDay> {
        guard member == AppData.meID else { return [] }
        return ExceptionRules.excusedDays(data.exceptions, habit: habit)
    }

    /// My saved days for a habit (others' saves are not local). A save covers a whole missed period.
    private func savedDaysFor(_ habit: Habit.ID, member: UUID) -> Set<LocalDay> {
        member == AppData.meID ? savedDaysSet(habit) : []
    }

    /// Days a streak save covered for one of my habits.
    private func savedDaysSet(_ habit: Habit.ID) -> Set<LocalDay> { Set(data.savedDays[habit.uuidString] ?? []) }

    /// The consecutive missed DUE days ending yesterday for a habit (oldest first), that a streak save could cover.
    /// Days already done, excused or saved stop the run. Period habits are not covered here (a save there covers the
    /// previous period's last day, handled via the single missed day the prompt reports).
    func recentMissedDueDays(habit: Habit.ID) -> [LocalDay] {
        let sch = schedule(of: habit)
        let isSleep = self.habit(habit)?.sleep != nil
        if sch.countsInPeriods { return [] }
        let success = successDays(habit: habit, sleep: isSleep)
        let excusedOrSaved = ExceptionRules.excusedDays(data.exceptions, habit: habit).union(savedDaysSet(habit))
        let first = firstResultDay(habit) ?? todayKey
        var days: [LocalDay] = []
        var d = dayKey(for: habit, sleep: isSleep).adding(-1)
        while d >= first && days.count < 60 {
            if success.contains(d) || excusedOrSaved.contains(d) { break }   // the run of missed days ends here
            if sch.isDue(d) { days.append(d) }
            d = d.adding(-1)
        }
        return days.reversed()   // oldest first
    }

    /// Whether the habit counts streaks in a period unit (week/month/year), so the label reads "N <period> streak".
    func countsInWeeks(_ habit: Habit.ID) -> Bool { schedule(of: habit).countsInPeriods }

    /// The streak-label period for a habit, if any (for the "day/week/month/year streak" label).
    func streakPeriod(_ habit: Habit.ID) -> Period? { schedule(of: habit).period }

    /// For a times-per-period habit: how many of the target are done in the current period, and the target.
    func periodProgress(_ habit: Habit.ID) -> (done: Int, target: Int, period: Period)? {
        guard case .timesPerPeriod(let p, let target) = schedule(of: habit) else { return nil }
        let isSleep = self.habit(habit)?.sleep != nil
        let done = ScheduleStreak.countInPeriod(p, success: successDays(habit: habit, sleep: isSleep),
                                                anyDayInPeriod: dayKey(for: habit, sleep: isSleep), firstWeekday: firstWeekday)
        return (done, target, p)
    }

    /// The schedule to judge a group link by: my own habit's live schedule for me, the link's stored one for others.
    private func linkSchedule(_ link: GroupLink, member: UUID) -> Schedule {
        member == AppData.meID ? schedule(of: link.habitID) : link.schedule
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
        // An undo turns a done day back to none; it may take back a save the check-in earned.
        let isUndo = (data.results.first { $0.habitID == habit && $0.memberID == member && $0.day == day }?.status ?? .none) != .none
        let shared = member == AppData.meID ? sharedStreak(linkedTo: habit) : nil
        let sharedBefore = shared.map(sharedStatus)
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
        if member == AppData.meID { recomputeEarnedSaves(habit: habit, isUndo: isUndo) }
        settleSharedLedgers()
        if let shared, let sharedBefore, let now = sharedStreak(shared.id) {
            let after = sharedStatus(now)
            if let done = SharedCompletion.detect(streak: now, before: sharedBefore, after: after, me: AppData.meID) {
                sharedCompletion = done
            } else if sharedCompletion?.streakID == shared.id, !(after.currentPeriod?.allMet ?? false) {
                sharedCompletion = nil                     // an undo takes the moment back
            }
        }
        scheduleSharingSync()
    }

    // MARK: Streak saves (the ice-flame pool)

    /// Set when a check-in just earned a save, so the view can show a short toast. Cleared when read.
    @Published var justEarnedSave = false
    /// Set when my check-in just completed a shared goal for the period; Today shows a short banner.
    /// Stored here because extensions cannot hold state.
    @Published var sharedCompletion: SharedCompletion?

    /// Saves ready to spend right now (0...3).
    var savesAvailable: Int { data.saveBalance }

    /// The first day of a habit's current run (nil when there is no live streak). Days kept by a save or an excuse,
    /// and non-due days, bridge the run; for a period habit, the first period of the run of met periods.
    func runStart(habit: Habit.ID) -> LocalDay? {
        let isSleep = self.habit(habit)?.sleep != nil
        let sch = schedule(of: habit)
        let success = successDays(habit: habit, sleep: isSleep)
        guard let first = success.min() else { return nil }
        let today = dayKey(for: habit, sleep: isSleep)
        if case .timesPerPeriod(let p, let target) = sch {
            let excused = excusedDaysFor(habit, member: AppData.meID)
            let saved = savedDaysSet(habit)
            func met(_ d: LocalDay) -> Bool {
                ScheduleStreak.periodMet(p, target: target, success: success, anyDayInPeriod: d,
                                         firstWeekday: firstWeekday, excused: excused, saved: saved)
            }
            var cursor = today
            if !met(cursor) { cursor = Schedule.periodStart(p, of: cursor, firstWeekday: firstWeekday).adding(-1) }
            var start: LocalDay?
            while cursor >= first, met(cursor) {
                start = Schedule.periodStart(p, of: cursor, firstWeekday: firstWeekday)
                cursor = start!.adding(-1)
            }
            return start
        }
        let skipped = skippedDays(habit: habit, member: AppData.meID)
        var d = success.contains(today) ? today : today.adding(-1)
        var start: LocalDay?
        while d >= first {
            if success.contains(d) && sch.isDue(d) { start = d }
            else if !(skipped.contains(d) || !sch.isDue(d)) { break }
            d = d.adding(-1)
        }
        return start
    }

    /// One step of the earn ledger for a habit (see `StreakSaves.step`). Toasts quietly when a save is earned.
    private func recomputeEarnedSaves(habit: Habit.ID, isUndo: Bool = false) {
        let key = habit.uuidString
        let step = StreakSaves.step(milestones: data.earnedMilestones[key] ?? [], runStart: data.earnedRunStart[key],
                                    balance: data.saveBalance, streak: current(habit: habit),
                                    currentRunStart: runStart(habit: habit), isUndo: isUndo)
        guard step.milestones != (data.earnedMilestones[key] ?? []) || step.runStart != data.earnedRunStart[key]
                || step.balance != data.saveBalance else { return }
        commit { d in
            d.earnedMilestones[key] = step.milestones.isEmpty ? nil : step.milestones
            d.earnedRunStart[key] = step.runStart
            d.saveBalance = step.balance
        }
        if step.earned > 0 { justEarnedSave = true }
    }

    /// First open after the update: existing streaks count as already earned, so no saves are backfilled.
    private func initializeSavesIfNeeded() {
        guard !data.savesInitialized else { return }
        var milestones: [String: [Int]] = [:], starts: [String: LocalDay] = [:]
        for h in data.habits {
            let m = StreakSaves.milestones(upTo: current(habit: h.id)).sorted()
            if !m.isEmpty { milestones[h.id.uuidString] = m }
            if let s = runStart(habit: h.id) { starts[h.id.uuidString] = s }
        }
        commit { d in
            d.earnedMilestones = milestones
            d.earnedRunStart = starts
            d.saveBalance = 0
            d.savesInitialized = true
        }
    }

    /// Whether a day can be covered by a streak save: the same window as a backfill (the missed due day, until the end
    /// of today), not a sleep night the phone failed, not an honest miss, not already excused/saved, not a non-due day,
    /// and not a day already final in a group.
    func canUseSaveForDay(habit: Habit.ID, day: LocalDay) -> Bool {
        let isSleep = self.habit(habit)?.sleep != nil
        guard schedule(of: habit).isDue(day) else { return false }                 // non-due day
        guard !savedDaysSet(habit).contains(day) else { return false }             // already saved
        guard !ExceptionRules.excusedDays(data.exceptions, habit: habit).contains(day) else { return false }  // already excused
        guard !dayLockedInGroup(habit: habit, day: day) else { return false }      // final in a group (36h)
        // A sleep night the phone settled as a miss stays a miss (accountability).
        if isSleep {
            let failed = effectiveResults.contains {
                $0.habitID == habit && $0.memberID == AppData.meID && $0.day == day && $0.settled && $0.status == .failed
            }
            if failed { return false }
        }
        return true
    }

    /// Spend saves to cover a missed gap for one habit, oldest day first. All-or-nothing: if there are not enough
    /// saves for the whole gap, nothing is spent and false is returned. Each covered day must pass `canUseSaveForDay`.
    @discardableResult
    func useStreakSaves(habit: Habit.ID, missedDays: [LocalDay]) -> Bool {
        let usable = missedDays.filter { canUseSaveForDay(habit: habit, day: $0) }
        guard let plan = StreakSaves.plan(missedDueDays: usable, available: savesAvailable),
              plan.days.count == missedDays.count else { return false }            // partial gap: refuse
        commit { d in
            var saved = d.savedDays[habit.uuidString] ?? []
            saved.append(contentsOf: plan.days)
            d.savedDays[habit.uuidString] = Array(Set(saved)).sorted()
            d.saveBalance = max(0, d.saveBalance - plan.cost)
            for day in plan.days {
                var asked = d.askedMissedDays[habit.uuidString] ?? []
                if !asked.contains(day) { asked.append(day) }
                d.askedMissedDays[habit.uuidString] = Array(asked.sorted().suffix(60))
            }
        }
        // Covering a day may complete a new 7-multiple (a saved day counts toward the next milestone).
        recomputeEarnedSaves(habit: habit)
        scheduleSharingSync()
        return true
    }

    // MARK: Missed-day prompt ("did you forget to tap in?")

    /// One row in the missed-day sheet.
    struct MissedPrompt: Identifiable, Equatable {
        var habitID: Habit.ID
        var emoji: String
        var name: String
        var day: LocalDay          // the day (or night) that was missed; for a week schedule, the last day of that week
        var lostStreak: Int        // the streak the person would lose if they say "no"
        var lockedInGroup: Bool    // a shared group already made this day final (36h rule): no backfill
        var awayDays: Int          // >1 when the app was closed for several days; only `day` can be backfilled
        var period: Period?        // set for a times-per-period habit: the label reads "N week/month/year streak"
        var id: Habit.ID { habitID }
    }

    /// The earliest local day this habit has any result for (nil when it has none).
    private func firstResultDay(_ habit: Habit.ID) -> LocalDay? {
        data.results.filter { $0.habitID == habit && $0.memberID == AppData.meID && $0.status != .none }.map(\.day).min()
    }

    /// Whether a shared group has already locked a given day for this habit (its member-day is final, D1).
    private func dayLockedInGroup(habit: Habit.ID, day: LocalDay) -> Bool {
        // A day that has not ended yet can't be final (memberDay reports not-counted future days as "final" for the
        // ledger, which is not a lock).
        guard day < todayKey else { return false }
        let index = GroupStreakRules.index(effectiveResults)
        for g in data.groups where g.remote != nil {
            guard let me = g.members.first(where: \.isMe),
                  g.links(of: AppData.meID).contains(where: { $0.habitID == habit && $0.unlinkedDay == nil }) else { continue }
            if rules.memberDay(me, in: g, day: day, results: index, now: now()).final { return true }
        }
        return false
    }

    /// The rows to show in the "did you forget?" sheet on this open. One entry per missed habit, at most one sheet.
    func missedPrompts() -> [MissedPrompt] {
        var rows: [MissedPrompt] = []
        for habit in data.habits {
            let isSleep = habit.sleep != nil
            let todayK = dayKey(for: habit.id, sleep: isSleep)
            let sch = habit.schedule
            let success = successDays(habit: habit.id, sleep: isSleep)
            let asked = Set(data.askedMissedDays[habit.id.uuidString] ?? [])
            let out: MissedDayRules.Outcome
            if case .timesPerPeriod(let p, let target) = sch {
                out = MissedDayRules.timesPerPeriod(period: p, target: target, successDays: success, today: todayK,
                                                    firstWeekday: firstWeekday, firstDay: success.min(),
                                                    createdDay: createdDay(of: habit.id), asked: asked,
                                                    excusedDays: ExceptionRules.excusedDays(data.exceptions, habit: habit.id))
            } else {
                let prev = todayK.adding(-1)
                // The phone already knows a sleep night was a miss (Screen Time fail / honest miss): never ask.
                let phoneKnowsMiss = isSleep && effectiveResults.contains {
                    $0.habitID == habit.id && $0.memberID == AppData.meID && $0.day == prev && $0.settled && $0.status == .failed
                }
                out = MissedDayRules.dayBased(
                    schedule: sch, successDays: success, today: todayK,
                    firstDay: firstResultDay(habit.id), createdDay: createdDay(of: habit.id),
                    asked: asked, phoneKnowsMiss: phoneKnowsMiss,
                    excusedDays: ExceptionRules.excusedDays(data.exceptions, habit: habit.id),
                    skipped: skippedDays(habit: habit.id, member: AppData.meID))
            }
            guard out.ask else { continue }
            let away = sch.countsInPeriods ? 1 : awayDays(habit: habit.id, isSleep: isSleep, today: todayK)
            rows.append(MissedPrompt(habitID: habit.id, emoji: habit.emoji, name: habit.name, day: out.missedDay,
                                     lostStreak: out.lostStreak,
                                     lockedInGroup: dayLockedInGroup(habit: habit.id, day: out.missedDay),
                                     awayDays: away, period: sch.period))
        }
        return rows
    }

    /// The day the habit was created: the first result day, else today (a habit made today).
    private func createdDay(of habit: Habit.ID) -> LocalDay { firstResultDay(habit) ?? todayKey }

    /// How many days in a row ending yesterday had no success (how long the app was effectively away).
    private func awayDays(habit: Habit.ID, isSleep: Bool, today: LocalDay) -> Int {
        let days = successDays(habit: habit, sleep: isSleep)
        var d = today.adding(-1)
        var count = 0
        while count < 400 && !days.contains(d) && d >= createdDay(of: habit) { count += 1; d = d.adding(-1) }
        return max(1, count)
    }

    /// "Yes, I did it": write a late check-in for the missed day. Allowed only for the immediately previous day, only
    /// until the end of today, and never for a day a group has already locked (rule 3). Marks the day asked either way.
    @discardableResult
    func backfillMissedDay(habit: Habit.ID, day: LocalDay? = nil) -> Bool {
        let isSleep = self.habit(habit)?.sleep != nil
        let prev = day ?? dayKey(for: habit, sleep: isSleep).adding(-1)
        markMissedDayAsked(habit: habit, day: prev)
        guard !dayLockedInGroup(habit: habit, day: prev) else { return false }   // locked in a group: cannot change
        let stamp = now()
        let tz = timeZone.identifier
        commit { d in
            if let i = d.results.firstIndex(where: { $0.habitID == habit && $0.memberID == AppData.meID && $0.day == prev }) {
                guard !d.results[i].settled else { return }
                d.results[i].status = .done
                d.results[i].late = true
                d.results[i].updatedAt = stamp
                d.results[i].timeZoneID = tz
            } else {
                d.results.append(DayResult(memberID: AppData.meID, habitID: habit, day: prev, status: .done,
                                           updatedAt: stamp, timeZoneID: tz, late: true))
            }
        }
        recomputeEarnedSaves(habit: habit)
        scheduleSharingSync()
        return true
    }

    /// "No, I missed it", or "Not now" when the day has passed: record that we asked, so the sheet never repeats.
    func recordMissedDayLoss(habit: Habit.ID, day: LocalDay? = nil) {
        markMissedDayAsked(habit: habit, day: day ?? dayKey(for: habit, sleep: self.habit(habit)?.sleep != nil).adding(-1))
    }

    private func markMissedDayAsked(habit: Habit.ID, day: LocalDay) {
        commit { d in
            var days = d.askedMissedDays[habit.uuidString] ?? []
            if !days.contains(day) { days.append(day) }
            d.askedMissedDays[habit.uuidString] = Array(days.sorted().suffix(60))   // keep the last 60
        }
    }

    // MARK: Exceptions (vacation / emergency / sick / planned break)

    /// Whether a habit is linked to at least one shared (real) group. Then an exception is a request, not an instant grant.
    func isHabitShared(_ habit: Habit.ID) -> Bool {
        data.groups.contains { g in g.remote != nil && g.links(of: AppData.meID).contains { $0.habitID == habit && $0.unlinkedDay == nil } }
    }

    /// The excused-day allowance for a habit: used, left, and when the next day comes back (pure numbers).
    func allowance(_ habit: Habit.ID) -> ExceptionRules.Allowance {
        ExceptionRules.allowance(myExceptions, habit: habit, today: todayKey)
    }

    /// My own exceptions (imported peers' exceptions carry an owner and never count against my allowance).
    private var myExceptions: [StreakException] { data.exceptions.filter { $0.ownerID == nil } }

    /// Planned breaks (and future excused days) that are not over yet, soonest first. Declined ones stay listed so the
    /// owner sees the group's answer.
    func upcomingBreaks(_ habit: Habit.ID) -> [StreakException] {
        myExceptions.filter { $0.habitID == habit && $0.endDay >= todayKey }.sorted { $0.startDay < $1.startDay }
    }

    /// A group must approve new excused days unless the habit is personal or I am the only real member everywhere.
    private func needsGroupApproval(_ habit: Habit.ID) -> Bool {
        isHabitShared(habit) && !data.groups.allSatisfy { g in
            g.remote == nil || !g.links(of: AppData.meID).contains { $0.habitID == habit && $0.unlinkedDay == nil }
                || g.members.filter { $0.state == .approved && !$0.isDemo }.count <= 1
        }
    }

    private func lockedDays(_ habit: Habit.ID, from: LocalDay, to: LocalDay) -> Set<LocalDay> {
        guard from <= to else { return [] }
        return Set((0...from.days(to: to)).map { from.adding($0) }.filter { dayLockedInGroup(habit: habit, day: $0) })
    }

    private func editErrorText(_ e: ExceptionRules.BreakEditError) -> String {
        switch e {
        case .pastDaysLocked: tr("Days that already passed can’t be changed.")
        case .backwards: tr("The end can’t be before the start.")
        case .tooLong: tr("A break can be at most 14 days.")
        case .tooFarAhead: tr("A break can’t start more than 60 days ahead.")
        case .overCap: tr("That’s more excused days than you have left.")
        case .overlap: tr("This overlaps another break.")
        case .finalInGroup: tr("This day is already locked in the group.")
        case .alreadyOver: tr("This break is already over.")
        }
    }

    /// Edit a break's dates and reason. Freed days go back to the allowance at once. For a group habit the original
    /// record keeps the days that stayed (and their approval); added days become a new request the group answers.
    @discardableResult
    func editBreak(_ id: UUID, start: LocalDay, end: LocalDay, reason: ExceptionReason) -> ExceptionResult {
        guard let e = myExceptions.first(where: { $0.id == id }) else { return .denied(tr("This break is already over.")) }
        let locked = lockedDays(e.habitID, from: min(e.startDay, start), to: max(e.endDay, end))
        switch ExceptionRules.editBreak(e, newStart: start, newEnd: end, today: todayKey, exceptions: myExceptions, lockedDays: locked) {
        case .failure(let err): return .denied(editErrorText(err))
        case .success(let change):
            let group = needsGroupApproval(e.habitID) && !change.added.isEmpty && e.state == .approved
            commit { d in
                guard let i = d.exceptions.firstIndex(where: { $0.id == id }) else { return }
                d.exceptions[i].reason = reason
                if group {
                    // Keep the approved part (old ∩ new); request each new run of added days separately.
                    let kept = Set(d.exceptions[i].daySet).subtracting(change.removed)
                    if let lo = kept.min(), let hi = kept.max() { d.exceptions[i].startDay = lo; d.exceptions[i].endDay = hi }
                    else { d.exceptions.remove(at: i) }
                    for run in Self.runs(change.added) {
                        d.exceptions.append(StreakException(habitID: e.habitID, startDay: run.lowerBound, endDay: run.upperBound,
                                                            reason: reason, note: e.note, shareNote: e.shareNote, state: .pending,
                                                            requestedAt: now(), timeZoneID: timeZone.identifier))
                    }
                } else {
                    d.exceptions[i].startDay = start
                    d.exceptions[i].endDay = end
                    if !needsGroupApproval(e.habitID) { d.exceptions[i].state = .approved }
                }
            }
            scheduleSharingSync()
            // Still waiting for the group (an extension, or an edit of a request not answered yet).
            return group || (needsGroupApproval(e.habitID) && e.state == .pending) ? .requested : .granted
        }
    }

    /// Cancel a break. A future break disappears; a started one ends yesterday. Withdrawing needs no approval.
    @discardableResult
    func cancelBreak(_ id: UUID) -> ExceptionResult {
        guard let e = myExceptions.first(where: { $0.id == id }) else { return .denied(tr("This break is already over.")) }
        let locked = lockedDays(e.habitID, from: max(e.startDay, todayKey), to: e.endDay)
        switch ExceptionRules.cancelBreak(e, today: todayKey, lockedDays: locked) {
        case .failure(let err): return .denied(editErrorText(err))
        case .success(let change):
            commit { d in
                guard let i = d.exceptions.firstIndex(where: { $0.id == id }) else { return }
                if let end = change.end { d.exceptions[i].endDay = end } else { d.exceptions.remove(at: i) }
            }
            scheduleSharingSync()
            return .granted
        }
    }

    /// Contiguous runs of days, oldest first.
    private static func runs(_ days: Set<LocalDay>) -> [ClosedRange<LocalDay>] {
        var out: [ClosedRange<LocalDay>] = []
        for d in days.sorted() {
            if let last = out.last, last.upperBound.adding(1) == d { out[out.count - 1] = last.lowerBound...d }
            else { out.append(d...d) }
        }
        return out
    }

    enum ExceptionResult: Equatable { case granted, requested, autoApproved, denied(String) }

    /// Request an exception for the missed previous day (or a single day). Personal habit: granted now (subject to the
    /// cap). Group habit: a pending request the group answers; a solo real member is auto-approved. A day already final
    /// in a group cannot be excused.
    @discardableResult
    func requestException(habit: Habit.ID, day: LocalDay, reason: ExceptionReason, note: String, shareNote: Bool) -> ExceptionResult {
        let note = Limits.clean(note, max: 80)
        // Only a due day can be excused. A times-per-week habit's every day is eligible, so this blocks only
        // off-days of a weekday / every-N schedule.
        guard schedule(of: habit).isDue(day) else { return .denied(tr("That day can’t be excused.")) }
        guard ExceptionRules.canRequestDay(day, today: dayKey(for: habit, sleep: self.habit(habit)?.sleep != nil)) else {
            return .denied(tr("That day can’t be excused."))
        }
        if dayLockedInGroup(habit: habit, day: day) { return .denied(tr("This day is already locked in the group.")) }
        return addException(habit: habit, start: day, end: day, reason: reason, note: note, shareNote: shareNote)
    }

    /// Plan a break (a date range) ahead of time. Personal: granted now within the limits. Group: a request per the rules.
    @discardableResult
    func planBreak(habit: Habit.ID, start: LocalDay, end: LocalDay, reason: ExceptionReason = .vacation,
                   note: String = "", shareNote: Bool = false) -> ExceptionResult {
        if let err = ExceptionRules.validateBreak(start: start, end: end, today: todayKey, exceptions: data.exceptions, habit: habit) {
            let text: String = switch err {
            case .tooLong: tr("A break can be at most 14 days.")
            case .tooFarAhead: tr("A break can’t start more than 60 days ahead.")
            case .backwards, .inThePast: tr("Pick a start day today or later.")
            case .overCap: tr("You’ve used all your excused days.")
            case .overlap: tr("This overlaps another break.")
            }
            return .denied(text)
        }
        return addException(habit: habit, start: start, end: end, reason: reason, note: Limits.clean(note, max: 80), shareNote: shareNote)
    }

    private func addException(habit: Habit.ID, start: LocalDay, end: LocalDay, reason: ExceptionReason,
                              note: String, shareNote: Bool) -> ExceptionResult {
        let shared = isHabitShared(habit)
        // Personal habit: enforce the cap here (a group request's cap is the group's call).
        if !shared {
            let length = start.days(to: end) + 1
            guard ExceptionRules.withinCap(data.exceptions, habit: habit, today: todayKey, adding: length) else {
                return .denied(tr("You’ve used all your excused days."))
            }
        }
        // A solo real member of every linked group is auto-approved; otherwise a group habit is pending.
        let solo = shared && data.groups.allSatisfy { g in
            g.remote == nil || !g.links(of: AppData.meID).contains { $0.habitID == habit && $0.unlinkedDay == nil }
                || g.members.filter { $0.state == .approved && !$0.isDemo }.count <= 1
        }
        let state: ExceptionState = (!shared || solo) ? .approved : .pending
        let e = StreakException(habitID: habit, startDay: start, endDay: end, reason: reason, note: note,
                                shareNote: shareNote, state: state, requestedAt: now(), timeZoneID: timeZone.identifier)
        commit { $0.exceptions.append(e) }
        // Mark the asked-about day so the prompt never repeats.
        if start == end { markMissedDayAsked(habit: habit, day: start) }
        if shared { scheduleSharingSync() }
        return shared ? (solo ? .autoApproved : .requested) : .granted
    }

    /// Exceptions awaiting a group's answer, for the group screen (own requests show as pending; others' as to-answer).
    func pendingExceptions(for group: FriendGroup) -> [StreakException] {
        let habitIDs = Set(group.links.filter { $0.unlinkedDay == nil }.map(\.habitID))
        return data.exceptions.filter { $0.state == .pending && habitIDs.contains($0.habitID) }
    }

    func answerException(_ id: UUID, approve: Bool) {
        commit { d in
            if let i = d.exceptions.firstIndex(where: { $0.id == id }) { d.exceptions[i].state = approve ? .approved : .declined }
        }
        scheduleSharingSync()
    }

    /// Whether a night is excused, so the Screen Time check must not fail it (rule: an exception covers the night).
    func nightIsExcused(habit: Habit.ID, night: LocalDay) -> Bool {
        ExceptionRules.excusedDays(data.exceptions, habit: habit).contains(night)
    }

    /// Turns pending group exceptions into declined once their day's final time has passed (36 h), like the flame rule.
    func settleExpiredExceptions() {
        let grace = rules.finalGrace
        commit { d in
            for i in d.exceptions.indices where d.exceptions[i].state == .pending {
                let e = d.exceptions[i]
                let tz = TimeZone(identifier: e.timeZoneID) ?? timeZone
                if now() >= e.endDay.end(in: tz).addingTimeInterval(grace) { d.exceptions[i].state = .declined }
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
            Membership(memberID: UUID(), name: $0, joinedAt: stamp, joinDay: day, isDemo: true, timeZoneID: tz, heartbeatDays: [day])
        }
        let people = [me] + others
        let links = people.flatMap { p in
            habitIDs.map { GroupLink(memberID: p.memberID, habitID: $0, isSleep: habit($0)?.sleep != nil, linkedDay: day,
                                     schedule: habit($0)?.schedule ?? .daily) }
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

    /// A pretend join request in a local (pretend) group, so the app can be tried without iCloud. Real groups have no
    /// approval step: being invited is the approval.
    func addPendingDemoMember(group id: FriendGroup.ID, name: String) {
        let m = Membership(memberID: UUID(), name: name, joinedAt: now(), joinDay: todayKey, state: .pending,
                           isDemo: true, timeZoneID: timeZone.identifier, heartbeatDays: [todayKey])
        editGroup(id) { $0.members.append(m) }
    }

    /// Allow: the person is in from now and counts from their next full day (D2). Their habits are the group's
    /// suggested goal if there is one, otherwise the same habits I linked (pretend people only).
    func approve(group id: FriendGroup.ID, member: UUID) {
        guard group(id)?.remote == nil else { return }
        let day = todayKey
        editGroup(id) { g in
            guard let i = g.members.firstIndex(where: { $0.memberID == member && $0.state == .pending }) else { return }
            g.members[i].state = .approved
            g.members[i].joinedAt = now()
            g.members[i].joinDay = day
            let mine = g.links(of: AppData.meID).filter { $0.unlinkedDay == nil }
            g.links += mine.map { GroupLink(memberID: member, habitID: $0.habitID, isSleep: $0.isSleep, linkedDay: day, schedule: $0.schedule) }
        }
    }

    func decline(group id: FriendGroup.ID, member: UUID) {
        guard group(id)?.remote == nil else { return }
        editGroup(id) { $0.members.removeAll { $0.memberID == member && $0.state == .pending } }
    }

    func isLinked(group: FriendGroup, habit: Habit.ID) -> Bool {
        group.links.contains { $0.memberID == AppData.meID && $0.habitID == habit && $0.unlinkedDay == nil }
    }

    /// Links or unlinks one of my habits. A new link counts from tomorrow; an unlink stops it from tomorrow.
    func setLinked(group id: FriendGroup.ID, habit: Habit.ID, _ on: Bool) {
        let day = todayKey
        let isSleep = self.habit(habit)?.sleep != nil
        let sch = schedule(of: habit)
        editGroup(id) { g in
            let open = g.links.firstIndex { $0.memberID == AppData.meID && $0.habitID == habit && $0.unlinkedDay == nil }
            if on, open == nil {
                g.links.append(GroupLink(memberID: AppData.meID, habitID: habit, isSleep: isSleep, linkedDay: day, schedule: sch))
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
                                             schedule: linkSchedule(link, member: m.memberID), firstWeekday: firstWeekday,
                                             skipped: skippedDays(habit: link.habitID, member: m.memberID))
            }
            return Standing(member: m, current: shown.max() ?? 0,
                            best: links.map { best(habit: $0.habitID, member: m.memberID, sleep: $0.isSleep, schedule: linkSchedule($0, member: m.memberID)) }.max() ?? 0,
                            doneToday: !links.isEmpty && links.allSatisfy { isCheckedInToday(habit: $0.habitID, member: m.memberID, sleep: $0.isSleep) })
        }
        .sorted { ($0.current, $0.best, $1.member.name) > ($1.current, $1.best, $0.member.name) }
    }
}
