#if !NO_SCREEN_TIME
import FamilyControls
#endif
import Foundation

final class AppModel: ObservableObject, LocalStore {
    @Published private(set) var data: AppData { didSet { dataMirror.set(data) } }
    /// A locked copy of `data`, so the sync code can read a snapshot from any thread without waiting for the main thread.
    let dataMirror = DataMirror()
    private let repository: FunStreakRepository
    private let calculator: StreakCalculator
    private let nightStore: SleepNightStore
    let limitStore: ScreenLimitStore
    let screenTime: ScreenTimeMonitoring
    /// The 36 h grace after a day ends, for "did you forget?" backfills (same constant shared streaks use).
    private let finalGrace = ResultIndex.finalGrace
    private let now: () -> Date

    // Sharing (M6). `backend` is nil in tests that do not need iCloud and in a build without it.
    let backend: SharingBackend?
    /// Plan B: shared streaks on the CloudKit public database (docs/PUBLIC_DB_PLAN.md). Nil without iCloud.
    let publicStore: PublicStore?
    let keyStore: KeyStore
    var publicSync: PublicStreakSync?
    /// P9: the hidden-people list in iCloud key-value storage (nil in tests and without iCloud).
    var hiddenPhotosSync: HiddenPhotosSync?
    /// Feed: the pending like save (debounced) and when the Feed last read everyone's likes.
    var likeSaveTask: Task<Void, Never>?
    @Published var feedRefreshedAt: Date?
    /// An opened invite link waiting for the join sheet (Plan B).
    @Published var pendingPublicJoin: PendingPublicJoin?
    /// Why opening, pasting or joining an invite did not work. Shown as an alert by the root view.
    @Published var joinError: String?
    /// A "Going to bed" tap waiting for "Tap anyway": the phone was already used past the limit tonight.
    @Published var sleepTapWarning: Habit.ID?
    /// Opens the debug report from a join error (the join sheet or the root alert).
    @Published var showDebugReport = false
    @Published var cloudStatus: CloudStatus = .unknown
    @Published var sharingBusy = false
    /// Which holder owns the sharing gate; a waiter that gave up after the timeout takes it over.
    var sharingGateTicket = 0
    @Published var sharingError: String?
    /// The scrubbed technical cause of `sharingError` (CloudKit code and step), shown as a small "Details" line.
    @Published var sharingDetail: String?
    /// The shared streak whose refresh failed; the Feed banner's "Fix" opens it.
    @Published var sharingErrorStreak: UUID?
    /// True once the comments of every shared streak were read in this launch; only then are comment notifications decided.
    var commentsReadThisLaunch = false
    var syncToken = UUID()                                    // which sync run owns `syncRun` (see the watchdog in syncGroups)
    var feedToken = UUID()
    var pushRun: Task<Void, Never>?                           // a silent push waiting a few seconds to join the others
    var pushFirst: Set<UUID> = []                             // the groups the waiting pushes named
    /// A shared streak the Today screen should open (set after a join, also on a cold launch).
    @Published var openSharedID: UUID?
    /// A new personal habit was just saved: Today shows Personal (it is hidden under Groups).
    @Published var openHabitID: UUID?
    /// Join notifications: the question to show now, the one waiting for a sheet to close, and whether the system has them off.
    @Published var notifyPrompt: NotifyMoment?
    @Published var pendingNotify: NotifyMoment?
    @Published var notificationsOff = false
    /// After a check-in on a habit linked to a shared streak: the optional "photo or a few words" sheet.
    @Published var postPrompt: PostPrompt?
    /// A post to open in the Feed (from the Activity list or a tapped notification).
    @Published var pendingOpenPost: PendingPost?
    var seenInMemory: Date?
    /// The last save to disk failed (shown as one line on Today).
    @Published var saveFailed = false
    /// Personal-habit posts (local files only) and their index.
    var personalStore = PersonalPostStore()
    @Published var personalIndex: [PersonalPost] = []
    /// Settings: "Ask for a photo after check-in" (on by default).
    var askForPhoto: Bool { UserDefaults.standard.object(forKey: "askForPhoto") as? Bool ?? true }
    var syncTask: Task<Void, Never>?
    /// The sync that is running now (owned by the model, not by a screen) and whether another was asked for meanwhile.
    var syncRun: Task<Void, Never>?
    var syncAgain = false
    /// Groups to sync before the others in the next round (my check-in's groups, a push's group).
    var syncFirst: Set<UUID> = []
    /// A check-in waiting to reach its group(s): when it was tapped (the debug report says how long it took).
    @Published var checkInSendingSince: Date?
    @Published var lastCheckInSentAt: Date?
    var feedRun: Task<Void, Never>?
    /// Light polling while a sharing screen is open (watchers), with backoff; and the remote switch (see RemoteConfig).
    var pollTask: Task<Void, Never>?
    var watchers = 0
    var pollStep = 0
    var remoteConfig: RemoteConfig?
    var configCheckedAt: Date?
    @Published var serviceNotice: String?
    var updatesTask: Task<Void, Never>?
    var lastSyncAt: Date?

    enum CloudStatus: Equatable { case unknown, available, noAccount, restricted, unavailable }

    init(repository: FunStreakRepository = JSONFileRepository.default,
         calculator: StreakCalculator = StreakCalculator(),
         nightStore: SleepNightStore = AppGroupNightStore(),
         screenTime: ScreenTimeMonitoring = DeviceActivityScreenTime(),
         limitStore: ScreenLimitStore = AppGroupScreenLimitStore(),
         now: @escaping () -> Date = Date.init,
         backend: SharingBackend? = nil,
         publicStore: PublicStore? = nil,
         keyStore: KeyStore = KeychainKeyStore()) {
        self.backend = backend
        self.publicStore = publicStore
        self.keyStore = keyStore
        self.repository = repository
        self.calculator = calculator
        self.nightStore = nightStore
        self.screenTime = screenTime
        self.limitStore = limitStore
        self.now = now
        // If the file cannot be read (I/O error, or file protection while the phone is locked), do NOT start from an
        // empty AppData and overwrite the real file. Stay read-only until a later load works (review point 31).
        do {
            self.data = try repository.load()
        } catch {
            self.data = AppData()
            self.loadFailed = true
        }
        stampDayStart()
        dataMirror.set(data)
        refresh()
        startSharing()
        personalIndex = personalStore.all()
    }

    /// True when the on-disk data could not be read. While set, nothing is saved, so the real file is never clobbered.
    private(set) var loadFailed = false

    func commit(_ change: (inout AppData) -> Void) {
        change(&data)
        guard !loadFailed else { return }
        // A failed save (disk full, file protection) is no longer silent: one line says so, and the next change tries again.
        do { try repository.save(data); if saveFailed { saveFailed = false } } catch { if !saveFailed { saveFailed = true } }
        // At once, not after the reminder refresh: a "Going to bed" tap lights the fire for the Screen Time extension, and the
        // phone is often locked right after (a delayed write then never ran, so the 80% and "fire went out" notes stayed quiet).
        if Self.writesExtensionConfig { writeLimitWarningConfigs() }
        scheduleReminderRefresh()            // a check-in, a break, an edited bedtime or limit: the reminders follow at once
    }

    /// Like `commit`, but the change only reaches memory once it is on disk; a failed save throws and changes nothing.
    /// The migration uses it so a step is never "done" in memory only (review M5a #9).
    func commitOrThrow(_ change: (inout AppData) -> Void) throws {
        guard !loadFailed else { throw CocoaError(.fileReadUnknown) }
        var next = data
        change(&next)
        try repository.save(next)
        data = next
    }

    /// True while the migration's cloud step runs, so a second start (launch plus Yes) waits its turn (review M5a #7).
    var migrationRunning = false
    /// The coalesced refresh of sleep reminders and Screen Time warnings after a change (AppModel+Reminders).
    var reminderTask: Task<Void, Never>?
    /// Why the last migration step stopped (a failed save or backup), for the sheet and Settings. Nil when fine.
    @Published var groupsMigrationError: String?

    /// Retries reading the file (call when the app becomes active). Clears `loadFailed` on success.
    func retryLoadIfNeeded() {
        guard loadFailed, let reloaded = try? repository.load() else { return }
        data = reloaded
        loadFailed = false
        stampDayStart()
        refresh()
    }

    var timeZone: TimeZone { calculator.calendar.timeZone }
    var calendar: Calendar { calculator.calendar }
    var today: Date { DayClock.start(of: todayKey, in: timeZone, startHour: dayStartHour) }
    /// The start hour in force now (0 until the 4 AM switch moment of the update, then 4).
    var dayStartHour: Int { DayClock.effectiveHour(now(), from: dayStartFromCache) }
    /// A copy of `data.dayStartFrom` outside `data`: "today" is read inside `commit` closures, where `data` is being written
    /// and must not be read (Swift exclusive access). Set with the stamp and after every load.
    private(set) var dayStartFromCache: Date?
    var todayKey: LocalDay { DayClock.day(for: now(), in: timeZone, startHour: dayStartHour) }

    /// The day a date picker's date means (see `DayClock.picked`).
    func pickedDay(_ date: Date) -> LocalDay { DayClock.picked(date, now: now(), in: timeZone, startHour: dayStartHour) }

    /// The first launch of the build with the 4 AM day stamps when it takes effect (never re-stamped, never re-buckets data).
    private func stampDayStart() {
        if data.dayStartFrom == nil, !loadFailed {
            let at = DayClock.switchMoment(firstLaunch: now(), in: timeZone)
            commit { $0.dayStartFrom = at }
        }
        dayStartFromCache = data.dayStartFrom
    }
    var currentTime: Date { now() }

    /// Daily habits use today's date; sleep habits use tonight's night key (a tap at 00:20 is still last night).
    /// `sleep` is given for another person's habit, which is not in my own habit list.
    func dayKey(for habit: Habit.ID, sleep: Bool? = nil) -> LocalDay {
        (sleep ?? (self.habit(habit)?.sleep != nil)) ? NightKey.night(for: now(), in: timeZone) : todayKey
    }

    /// Settles sleep nights from the Screen Time store, the streak-save ledger and the shared streaks' ledgers.
    /// Call on launch and whenever the app comes back.
    func refresh() {
        commit { d in
            for (i, r) in d.results.enumerated() where !r.settled {
                if let settled = settledSleepResult(r, in: d) { d.results[i] = settled }
            }
            settleScreenLimits(&d)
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
        }
    }

    /// The first night that counts as a sleep night for a habit switched to sleep (`settledSleepResult` skips older days).
    func markSleepStart(_ id: Habit.ID) {
        let night = NightKey.night(for: now(), in: timeZone)
        commit { $0.sleepFrom[id.uuidString] = night }
    }

    func deleteHabit(_ id: Habit.ID) {
        commit { d in
            d.habits.removeAll { $0.id == id }
            d.results.removeAll { $0.habitID == id }
        }
        screenTime.stopMonitoring(habitID: id)
        SelectionStore.remove(id)
        personalStore.deleteAll(habit: id)                      // its personal photos and notes go with it
        reloadPersonal()
    }

    func habit(_ id: Habit.ID) -> Habit? { data.habits.first { $0.id == id } }

    // MARK: Results

    private var settler: SleepSettler { SleepSettler(calendar: calculator.calendar) }

    /// The owner's sleep result once its night is settled from the Screen Time store, else nil.
    private func settledSleepResult(_ r: DayResult, in d: AppData) -> DayResult? {
        guard r.memberID == AppData.meID, r.status != .none,
              let habit = d.habits.first(where: { $0.id == r.habitID }), let sleep = habit.sleep else { return nil }
        // A habit that became a sleep habit later: its earlier days are plain check-ins, never re-judged.
        if let from = d.sleepFrom[habit.id.uuidString], r.day < from { return nil }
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
        let isSleep = sleep ?? (self.habit(habit)?.isPhoneJudged == true)
        let from = member == AppData.meID ? data.sleepFrom[habit.uuidString] : nil
        return Set(effectiveResults.filter { r in
            // Days before a habit became a sleep habit count as plain check-ins.
            let judged = isSleep && (from.map { r.day >= $0 } ?? true)
            return r.habitID == habit && r.memberID == member && (judged ? r.status == .passed : r.isSuccess)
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
            skipped.formUnion(pausedLimitDays(habit))         // a Screen Time day we could not judge neither counts nor breaks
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
        // Over the limit today: the streak is already lost (it would only show at 04:00 otherwise).
        if member == AppData.meID, let h = self.habit(habit), h.screenLimit != nil,
           data.results.contains(where: { $0.habitID == habit && $0.memberID == member && $0.day == limitToday && $0.status == .failed }) {
            return 0
        }
        return current(habit: habit, member: member, sleep: sleep, schedule: schedule(of: habit))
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

    /// Feed F1: my current and best streak for a habit as of the end of `day` (the same rules as `current`/`best`,
    /// on the history up to that day). Used to recompute milestone marks on every publish.
    func streakAsOf(habit: Habit.ID, day: LocalDay) -> (cur: Int, best: Int) {
        let sch = schedule(of: habit)
        let success = successDays(habit: habit, member: AppData.meID, sleep: nil).filter { $0 <= day }
        if case .timesPerPeriod(let p, let target) = sch {
            let ex = excusedDaysFor(habit, member: AppData.meID).filter { $0 <= day }
            let sv = savedDaysFor(habit, member: AppData.meID).filter { $0 <= day }
            return (ScheduleStreak.periods(p, target: target, success: success, today: day, firstWeekday: firstWeekday,
                                           firstDay: success.min(), excused: ex, saved: sv),
                    ScheduleStreak.periodsBest(p, target: target, success: success, today: day, firstWeekday: firstWeekday,
                                               firstDay: success.min(), excused: ex, saved: sv))
        }
        let skipped = skippedDays(habit: habit, member: AppData.meID).filter { $0 <= day }
        return (ScheduleStreak.dayBased(sch, success: success, today: day, firstDay: success.min(), skipped: skipped),
                ScheduleStreak.dayBasedBest(sch, success: success, today: day, firstDay: success.min(), skipped: skipped))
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

    /// How the latest finished night went, for the sleep card: counted, not counted and why, or excused. Nil while nothing is final
    /// (or a night nobody tapped for, when there never was a streak).
    func sleepResult(habit id: Habit.ID) -> SleepNightResult? {
        guard let h = habit(id), let sleep = h.sleep else { return nil }
        let now = now()
        let tonight = NightKey.night(for: now, in: timeZone)
        let night = settler.settleTime(night: tonight.start(in: timeZone), settings: sleep) <= now ? tonight : tonight.adding(-1)
        let tapped = (result(habit: id, member: AppData.meID, day: night)?.status ?? .none) != .none
        let outcome = settler.outcome(night: night.start(in: timeZone), checkedIn: tapped, settings: sleep,
                                      failed: nightStore.failedNights(habit: id), ended: nightStore.endedNights(habit: id), now: now)
        return SleepNightResult.make(due: h.schedule.isDue(night), tapped: tapped, outcome: outcome,
                                     excused: nightIsExcused(habit: id, night: night), accessOn: screenTime.isAuthorized,
                                     hadStreak: best(habit: id) > 0)
    }

    /// Tonight (a due, not excused sleep night) the phone was already used past the limit since bedtime, so it cannot count.
    func sleepAlreadyFailedTonight(_ id: Habit.ID) -> Bool {
        guard let h = habit(id), h.sleep != nil else { return false }
        let night = dayKey(for: id, sleep: true)
        guard h.schedule.isDue(night), !nightIsExcused(habit: id, night: night) else { return false }
        return nightStore.failedNights(habit: id).contains(night.start(in: timeZone))
    }

    /// The violation whose dying fire plays now, as "habit|day", else nil. Written by the Screen Time extension the moment the
    /// limit passed; read here on open and each minute. One per violation (see `markFireShown`).
    func pendingFireDeath() -> String? {
        let fires = FireViolations()
        for h in data.habits where h.sleep != nil || h.screenLimit != nil {
            let excused = ExceptionRules.excusedDays(data.exceptions, habit: h.id)
            let sleepHabit = h.sleep != nil
            let today = sleepHabit ? NightKey.night(for: now(), in: timeZone) : limitToday
            let day = FireViolations.pending(violations: fires.all(habit: h.id), shown: fires.shown(habit: h.id), today: today,
                                             lit: { d in
                guard sleepHabit else { return .always }
                // The fire was lit by "Going to bed": a violation before that tap, or with no tap, has no fire to kill.
                guard let r = self.result(habit: h.id, member: AppData.meID, day: d), r.status != .none else { return .never }
                return .at(r.updatedAt)
            }, excused: { excused.contains($0) })
            if let day { return "\(h.id.uuidString)|\(day)" }
        }
        return nil
    }

    func markFireShown(_ token: String) {
        let parts = token.split(separator: "|")
        guard parts.count == 2, let habit = UUID(uuidString: String(parts[0])), let day = LocalDay(String(parts[1])) else { return }
        FireViolations().markShown(day, habit: habit)
    }

    /// Starts or stops the nightly Screen Time check for a habit. Returns a message when it could not start.
    func syncMonitoring(for habit: Habit, selection: FamilyActivitySelection) -> String? {
        if habit.sleep != nil || habit.screenLimit != nil { Task { @MainActor in await askForReminderPermissionIfNeeded() } }
        if let limit = habit.screenLimit { return syncLimitMonitoring(habit, limit: limit, selection: selection) }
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

    /// The Screen Time extension's config is written on every change; unit tests turn it on only where they check it.
    static var writesExtensionConfig = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil

    /// On open: registers each habit's Screen Time check again when iOS has none or an older one (a habit set up before the
    /// 80% warning existed, or edited where the editor did not re-arm it). An identical registration is left alone, because
    /// registering again inside the window starts the count from zero.
    func rearmScreenTimeIfNeeded() {
        guard screenTime.isAuthorized else { return }
        for h in data.habits where h.isPhoneJudged {
            let selection = SelectionStore.load(h.id)
            guard !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty || !selection.webDomainTokens.isEmpty else { continue }
            let expected = h.screenLimit.map { ScreenTimeArm.limit($0.limitMinutes) } ?? h.sleep.map(ScreenTimeArm.sleep)
            guard let expected, ScreenTimeArm.needsRearm(expected: expected, registered: screenTime.registeredPlan(habitID: h.id, limit: h.screenLimit != nil),
                                                         lastArmed: ScreenTimeArm.lastArmed(h.id), now: now()) else { continue }
            if syncMonitoring(for: h, selection: selection) == nil { ScreenTimeArm.noteArmed(h.id, plan: expected, at: now()) }
        }
    }

    /// Whether iOS has this habit's check registered (read once when the editor opens, not on every redraw).
    func screenTimeRegistered(habitID: Habit.ID, limit: Bool) -> Bool { screenTime.registeredPlan(habitID: habitID, limit: limit) != nil }

    /// "Test the alert": a note arrives after 1 minute of use of the chosen apps, within 15 minutes. Nothing about the streak changes.
    func startScreenTimeTest(habitID: Habit.ID, selection: FamilyActivitySelection) -> String? {
        ScreenLimitWarnings.saveTestText(title: tr("Screen Time test"), body: tr("The Screen Time check works. This test does not change your streak."))
        Task { @MainActor in await askForReminderPermissionIfNeeded() }
        do { try screenTime.startTest(habitID: habitID, selection: selection); return nil }
        catch { return tr("Screen Time could not start. Try again on a real iPhone.") }
    }

    /// A Screen Time limit habit: arm (or re-arm) its daily check. The first save sets the first tracked day.
    private func syncLimitMonitoring(_ habit: Habit, limit: ScreenLimitSettings, selection: FamilyActivitySelection) -> String? {
        SelectionStore.save(selection, for: habit.id)
        guard screenTime.isAuthorized else { return tr("Screen Time access is off, so the phone check is not running.") }
        guard !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty || !selection.webDomainTokens.isEmpty
        else { return tr("Choose the apps that count to turn the limit on.") }
        let key = habit.id.uuidString
        let first = data.screenLimitFrom[key] == nil
        do {
            let counted = try screenTime.startLimitMonitoring(habitID: habit.id, limitMinutes: limit.limitMinutes, selection: selection,
                                                              countPastUse: true)
            let today = limitToday
            commit { d in
                if first {
                    d.screenLimitFrom[key] = ScreenLimitVerdict.trackingFrom(now: now(), in: timeZone, countsPastUse: counted)
                } else if !counted, !(d.screenLimitPaused[key] ?? []).contains(today) {
                    d.screenLimitPaused[key, default: []].append(today)    // re-armed without today's earlier use: cannot judge today
                }
            }
            return nil
        } catch { return tr("Screen Time could not start. Try again on a real iPhone.") }
    }

    /// Check in for today (tonight for sleep), or undo it. An undo is stored as `none` so it wins a later merge.
    func toggleToday(habit: Habit.ID, member: UUID = AppData.meID, confirmed: Bool = false) {
        // Only my own check-ins are made here; other people check in on their own phones.
        guard member == AppData.meID else { return }
        if self.habit(habit)?.screenLimit != nil { return }        // the phone judges a Screen Time limit day; there is no tap
        let day = dayKey(for: habit)
        let stamp = now()
        let tz = timeZone.identifier
        // An undo turns a done day back to none; it may take back a save the check-in earned.
        let isUndo = (data.results.first { $0.habitID == habit && $0.memberID == member && $0.day == day }?.status ?? .none) != .none
        // "Going to bed" after the phone was already used past the limit tonight: say so first; the person may still tap.
        if !confirmed, !isUndo, sleepAlreadyFailedTonight(habit) { sleepTapWarning = habit; return }
        let shared = member == AppData.meID ? sharedStreak(linkedTo: habit) : nil
        // One habit may count for several groups: each group's banner and today's post are checked on its own.
        let linkedGroups = member == AppData.meID ? sharedStreaks(linkedTo: habit) : []
        let before = Dictionary(uniqueKeysWithValues: linkedGroups.map { ($0.id, sharedStatus($0)) })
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
        if member == AppData.meID { recomputeEarnedSaves(habit: habit, isUndo: isUndo) }
        // A check-in on a habit in a shared streak offers a photo or a few words (never blocks the check-in; Skip changes nothing).
        let uiTestQuiet = ProcessInfo.processInfo.arguments.contains("-uiTestSeed") && !ProcessInfo.processInfo.arguments.contains("-postPrompt")
        if !isUndo, let shared {
            if let block = postBlock(shared) {
                if block == .noICloud, isLocalOnly(shared) {
                    // Never shared and no iCloud: write it as a personal post on this iPhone instead of a dead end.
                    if askForPhoto, self.habit(habit)?.sleep == nil, todayPersonal(habit) == nil, !uiTestQuiet {
                        postPrompt = PostPrompt(id: habit, habit: habit)
                    }
                // Never silent when photos and notes cannot be used: say why, once a day per streak (the streak screen always shows it).
                } else if askForPhoto, UserDefaults.standard.string(forKey: "postBlockShown.\(shared.id)") != "\(todayKey)" {
                    UserDefaults.standard.set("\(todayKey)", forKey: "postBlockShown.\(shared.id)")
                    postPrompt = PostPrompt(id: shared.id, block: block)
                }
            } else if askForPhoto, (shared.pub?.joinState == .joined || isLocalOnly(shared)), publicSync != nil,
                      todayPost(shared, user: shared.pub?.myUserID) == nil {
                postPrompt = PostPrompt(id: shared.id)
            }
        }
        // A personal habit (not in a shared streak): the same optional sheet, stored on this iPhone only. Not for sleep habits.
        if !isUndo, shared == nil, askForPhoto, self.habit(habit)?.sleep == nil, todayPersonal(habit) == nil, !uiTestQuiet {
            postPrompt = PostPrompt(id: habit, habit: habit)
        }
        if isUndo { deletePersonal(habit: habit, day: day) }     // taking the check-in back deletes its personal post
        // Taking a check-in back takes its photo back too (the record is deleted, not left on the server).
        if isUndo, let ps = publicSync, !linkedGroups.isEmpty {
            let ids = linkedGroups.map(\.id)
            Task { @MainActor [weak self] in for id in ids { await self?.withSharingGate { await ps.removePhoto(id, day: day) } } }
        }
        settleSharedLedgers()
        if !isUndo, !linkedGroups.isEmpty, publicSync != nil, linkedGroups.contains(where: { $0.pub != nil }) {
            checkInSendingSince = checkInSendingSince ?? now()
        }
        var shown = false
        for g in linkedGroups {
            guard let b = before[g.id], let now = sharedStreak(g.id) else { continue }
            let after = sharedStatus(now)
            if let done = SharedCompletion.detect(streak: now, before: b, after: after, me: AppData.meID) {
                if !shown { sharedCompletion = done; shown = true }          // one banner: the first group that completed
            } else if sharedCompletion?.streakID == g.id, !(after.currentPeriod?.allMet ?? false) {
                sharedCompletion = nil                     // an undo takes the moment back
            }
        }
        scheduleSharingSync(first: Set(linkedGroups.map(\.id)))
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
        let isSleep = self.habit(habit)?.isPhoneJudged == true
        guard schedule(of: habit).isDue(day) else { return false }                 // non-due day
        guard !pausedLimitDays(habit).contains(day) else { return false }          // already skipped
        guard !savedDaysSet(habit).contains(day) else { return false }             // already saved
        guard !ExceptionRules.excusedDays(data.exceptions, habit: habit).contains(day) else { return false }  // already excused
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
    /// People-groups locked a day once the group judged it. Shared streaks keep finished periods write-once instead, so
    /// a personal backfill never changes shared history; nothing is locked here any more.
    private func dayLockedInGroup(habit: Habit.ID, day: LocalDay) -> Bool { false }

    /// The rows to show in the "did you forget?" sheet on this open. One entry per missed habit, at most one sheet.
    func missedPrompts() -> [MissedPrompt] {
        var rows: [MissedPrompt] = []
        for habit in data.habits {
            if habit.screenLimit != nil { continue }          // the phone judges every day: never "did you forget?"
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
        sharedStreak(linkedTo: habit) != nil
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
    /// Breaks keep their personal meaning in shared streaks (v1): nobody else approves them.
    private func needsGroupApproval(_ habit: Habit.ID) -> Bool { false }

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
        case .finalInGroup: tr("This day is already locked in the shared streak.")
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
        if dayLockedInGroup(habit: habit, day: day) { return .denied(tr("This day is already locked in the shared streak.")) }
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
        // A break keeps its personal meaning in a shared streak (v1): it is granted at once and only excuses me there.
        let solo = true
        let state: ExceptionState = .approved
        let e = StreakException(habitID: habit, startDay: start, endDay: end, reason: reason, note: note,
                                shareNote: shareNote, state: state, requestedAt: now(), timeZoneID: timeZone.identifier)
        commit { $0.exceptions.append(e) }
        // Mark the asked-about day so the prompt never repeats.
        if start == end { markMissedDayAsked(habit: habit, day: start) }
        if shared { scheduleSharingSync() }
        return shared ? (solo ? .autoApproved : .requested) : .granted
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
        let grace = finalGrace
        commit { d in
            for i in d.exceptions.indices where d.exceptions[i].state == .pending {
                let e = d.exceptions[i]
                let tz = TimeZone(identifier: e.timeZoneID) ?? timeZone
                if now() >= e.endDay.end(in: tz).addingTimeInterval(grace) { d.exceptions[i].state = .declined }
            }
        }
    }

    // MARK: Old people-groups (kept only for the migration, plan §6.1)

    func group(_ id: FriendGroup.ID) -> FriendGroup? { data.groups.first { $0.id == id } }
}

/// A lock-guarded copy of the app data (see `AppModel.snapshot`).
final class DataMirror: @unchecked Sendable {
    private let lock = NSLock()
    private var value = AppData()
    func set(_ new: AppData) { lock.lock(); value = new; lock.unlock() }
    func get() -> AppData { lock.lock(); defer { lock.unlock() }; return value }
}
