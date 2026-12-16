import Foundation

/// The app side of shared streaks: create one from a habit, and judge it with `SharedStreakRules` from the same data the
/// personal streaks use. Nothing here writes a check-in, a personal streak or a personal best.
extension AppModel {
    /// Breaks and saves reach the shared rules only through these two closures (plan §4.4). The lookups are built once
    /// per call into sets, so judging does not copy or scan the data for every day (review M2d #3).
    var sharedRules: SharedStreakRules {
        var r = SharedStreakRules()
        var myExcused: [UUID: Set<LocalDay>] = [:]
        for h in data.habits { myExcused[h.id] = ExceptionRules.excusedDays(data.exceptions, habit: h.id) }
        let mySaved = data.savedDays.mapValues(Set.init)
        let others = data.exceptions.filter { $0.ownerID != nil && $0.state == .approved }
        let otherSaved = Set(data.results.filter(\.saved).map { ResultIndex.Key(memberID: $0.memberID, habitID: $0.habitID, day: $0.day) })
        let habits = Set(data.habits.map(\.id))
        r.onBreak = { member, habit, day in
            if member == AppData.meID { return myExcused[habit]?.contains(day) ?? false }
            return others.contains { $0.ownerID == member && $0.habitID == habit && $0.covers(day) }
        }
        r.saved = { member, habit, day in
            if member == AppData.meID { return mySaved[habit.uuidString]?.contains(day) ?? false }
            return otherSaved.contains(ResultIndex.Key(memberID: member, habitID: habit, day: day))
        }
        // My row needs a habit that still exists; another person's needs a published link.
        r.isUnlinked = { m in m.memberID == AppData.meID ? !habits.contains(m.habitID) : m.habitID == SharedStreakSharing.noHabit }
        r.fallbackZone = timeZone
        return r
    }

    /// Whether this habit setup can be a shared streak in v1: not a Screen Time limit habit (sleep habits are fine: each member keeps their own bedtime), and daily, weekdays, every-N or
    /// weekly (month and year stay in the model but are not offered, §15 #19).
    static func canShare(_ schedule: Schedule, limit: Bool) -> Bool {
        guard !limit else { return false }                     // a Screen Time limit habit stays personal
        if case .timesPerPeriod(let p, _) = schedule { return p == .week }
        return true
    }

    func sharedStreak(_ id: UUID) -> SharedStreak? { data.sharedStreaks.first { $0.id == id } }

    enum RenameResult: Equatable { case ok, notOwner, empty, filtered }
    static let sharedNameMax = 40

    /// Only the owner of a shared streak can change its title. It goes out in the owner's signed hub (the goal name is
    /// already part of it), so members get it on their next sync and older builds read it too. The owner's own habit keeps
    /// its name. No new field, no schema change.
    @discardableResult
    func renameSharedStreak(_ id: UUID, to raw: String, emoji: String? = nil) -> RenameResult {
        guard let s = sharedStreak(id) else { return .notOwner }
        if let pub = s.pub, !(pub.isOwner && pub.joinState == .joined) { return .notOwner }
        let name = Limits.clean(raw, max: Self.sharedNameMax).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .empty }
        if CommentFilter.blocks(name) { return .filtered }
        let e = emoji.map { $0.isEmpty ? s.goal.emoji : String($0.prefix(4)) } ?? s.goal.emoji
        guard name != s.goal.name || e != s.goal.emoji else { return .ok }
        commit { d in
            if let i = d.sharedStreaks.firstIndex(where: { $0.id == id }) { d.sharedStreaks[i].goal.name = name; d.sharedStreaks[i].goal.emoji = e }
        }
        scheduleSharingSync()
        return .ok
    }

    func canRenameSharedStreak(_ s: SharedStreak) -> Bool {
        guard let pub = s.pub else { return s.endedDay == nil }
        return pub.isOwner && pub.joinState == .joined
    }

    /// The shared streak a habit is linked to (one per habit in v1).
    func sharedStreak(linkedTo habit: Habit.ID) -> SharedStreak? {
        data.sharedStreaks.first { s in s.members.contains { $0.memberID == AppData.meID && $0.habitID == habit && $0.leftDay == nil } }
    }

    /// Every group this habit counts for (one habit may feed several groups; each group judges its own majority from the same
    /// day results, docs/MULTI_GROUP_HABIT_PLAN.md). Ended groups are left out.
    func sharedStreaks(linkedTo habit: Habit.ID) -> [SharedStreak] {
        data.sharedStreaks.filter { s in
            s.endedDay == nil && s.members.contains { $0.memberID == AppData.meID && $0.habitID == habit && $0.leftDay == nil }
        }
    }

    /// Makes a shared streak from one of my habits: the goal copies its name, emoji and schedule. I am the creator.
    /// Starts at 0 whatever my personal streak is. Returns nil when the habit cannot be shared or is already linked.
    @discardableResult
    func createSharedStreak(habit id: Habit.ID, startDay: LocalDay) -> SharedStreak? {
        guard let h = habit(id), Self.canShare(h.schedule, limit: h.screenLimit != nil), sharedStreak(linkedTo: id) == nil else { return nil }
        let today = todayKey
        // A new group starts on the majority rule (Revision 3); the goal target is the creator's own.
        let goal = SharedStreakGoal(name: Limits.clean(h.name, max: 40), emoji: h.emoji, schedule: h.schedule.validated(),
                                    rule: .majority, startDay: max(startDay, today), firstWeekday: calendar.firstWeekday)
        let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: displayName, habitID: id, joinDay: today,
                                    isCreator: true, timeZoneID: timeZone.identifier, heartbeatDays: [today],
                                    targets: [.init(from: today, target: MemberTargets.target(of: h.schedule))])
        let s = SharedStreak(id: UUID(), goal: goal, members: [me], createdDay: today)
        commit { $0.sharedStreaks.append(s) }
        return s
    }

    /// Each person's own current streak, for "🔥 12" after their name: mine from my habit, the others' from the
    /// FeedMarks in their member record (absent for an older build or before their first record: no number).
    func memberStreaks(_ s: SharedStreak) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        for m in s.members {
            if m.memberID == AppData.meID { out[m.memberID] = current(habit: m.habitID) }
            else if let u = m.userID, let f = s.feedMarks[u] { out[m.memberID] = f.cur }
        }
        return out
    }

    /// N3: the owner of a majority group sees one gentle line for the first friend with no check-in on the last 3 days
    /// (a quiet friend now counts as a miss). Day goals only: a weekly goal has days without check-ins by design.
    func quietLine(_ s: SharedStreak) -> String? {
        guard let pub = s.pub, pub.isOwner, pub.joinState == .joined, s.endedDay == nil,
              s.goal.rule(at: todayKey) == .majority, s.goal.schedule == .daily else { return nil }
        let today = todayKey
        let days = (1...ResultIndex.inactiveAfterDays).map { today.adding(-$0) }
        let done = Set(data.results.filter(\.isSuccess).map { "\($0.memberID)|\($0.day)" })
        let quiet = s.members.first { m in
            m.memberID != AppData.meID && m.leftDay == nil && m.joinDay <= days.last! && days.allSatisfy { !done.contains("\(m.memberID)|\($0)") }
        }
        return quiet.map { tr("\($0.name) has not checked in for 3 days. Nudge or remove?") }
    }

    /// My own row is always "present" on my phone (my heartbeat is this app open).
    private func withMyPresence(_ s: SharedStreak) -> SharedStreak {
        var copy = s
        let today = todayKey
        for i in copy.members.indices where copy.members[i].memberID == AppData.meID {
            let from = max(copy.members[i].joinDay.adding(-inactiveWindow), today.adding(-Limits.heartbeatDays))
            if from <= today { copy.members[i].heartbeatDays.formUnion((0...from.days(to: today)).map { from.adding($0) }) }
            // D2: my own target follows my habit at once, before it is published.
            if copy.members[i].leftDay == nil, let h = habit(copy.members[i].habitID) {
                copy.members[i].targets = MemberTargets.updated(copy.members[i].targets, current: MemberTargets.target(of: h.schedule),
                                                                joinDay: copy.members[i].joinDay, today: today)
            }
        }
        return copy
    }

    /// The streak's numbers right now, from the saved ledger plus the unfinished periods since.
    func sharedStatus(_ s: SharedStreak) -> SharedStreakStatus {
        sharedRules.status(withMyPresence(s), results: ResultIndex.index(effectiveResults), now: currentTime, today: todayKey)
    }

    /// Writes every newly finished period into the saved ledger (write-once), so a later undo or save never rewrites
    /// history (review M2d #1). Called on refresh and after a check-in.
    func settleSharedLedgers() {
        guard !data.sharedStreaks.isEmpty else { return }
        let rules = sharedRules
        let index = ResultIndex.index(effectiveResults)
        let ledgers = data.sharedStreaks.map { rules.extendLedger(withMyPresence($0), results: index, now: currentTime, today: todayKey) }
        guard ledgers != data.sharedStreaks.map(\.ledger) else { return }
        commit { d in
            for (i, l) in ledgers.enumerated() where i < d.sharedStreaks.count { d.sharedStreaks[i].ledger = l }
        }
    }

    /// My habit for this shared streak was deleted (or I want another): link a compatible one instead.
    func relinkSharedStreak(_ id: UUID, habit: Habit.ID) {
        guard let s = sharedStreak(id), let h = self.habit(habit), SharedStreakPeriods.isCompatible(h, s.goal),
              !sharedStreaks(linkedTo: habit).contains(where: { $0.id == id }) else { return }
        commit { d in
            guard let i = d.sharedStreaks.firstIndex(where: { $0.id == id }),
                  let m = d.sharedStreaks[i].members.lastIndex(where: { $0.memberID == AppData.meID && $0.leftDay == nil }) else { return }
            d.sharedStreaks[i].members[m].habitID = habit
        }
        scheduleSharingSync()
    }

    /// My linked habit is gone (the card and detail say so and offer to relink or leave).
    func isMyHabitMissing(_ s: SharedStreak) -> Bool {
        s.members.contains { $0.memberID == AppData.meID && $0.leftDay == nil && habit($0.habitID) == nil }
    }

    /// Removes a shared streak I am alone in from this phone. My habit, its check-ins and its streak stay.
    func deleteSharedStreak(_ id: UUID) {
        commit { $0.sharedStreaks.removeAll { $0.id == id } }
        if sharedCompletion?.streakID == id { sharedCompletion = nil }
    }

    // MARK: iCloud (M3b)

    /// One sharing step at a time: an action waits for a running sync (and the other way round), so a reconcile never
    /// publishes into a zone a leave just deleted (review M4b #13). Both run on the main actor, so check-and-set is safe.
    @MainActor
    func withSharingGate<T>(_ body: () async throws -> T) async rethrows -> T {
        // A step that never returns (a stuck network call) must not block every later action: after 60 s a waiter goes ahead.
        var waited = 0
        while sharingBusy && waited < 600 { try? await Task.sleep(for: .milliseconds(100)); waited += 1 }
        sharingGateTicket += 1
        let ticket = sharingGateTicket
        sharingBusy = true
        defer { if sharingGateTicket == ticket { sharingBusy = false } }
        return try await body()
    }

    // MARK: Leaving (M4)

    /// Which leave / delete / end buttons the detail shows: the same pure rule as groups.
    func sharedActions(_ s: SharedStreak) -> [GroupAction] {
        let others = s.members.filter { $0.memberID != AppData.meID && $0.leftDay == nil }.count
        if let pub = s.pub {
            let over = s.endedDay != nil || [.declined, .removed, .ended].contains(pub.joinState)
            return GroupActions.buttons(role: pub.isOwner ? .owner : .member, acceptedOthers: others,
                                        pendingInvites: pub.requests.count, ended: over)
        }
        return GroupActions.buttons(role: nil, acceptedOthers: others, pendingInvites: 0, ended: s.endedDay != nil)
    }

    @MainActor
    @discardableResult
    func leaveSharedStreak(_ id: UUID) async -> Bool {
        if let ps = publicSync, sharedStreak(id)?.pub != nil {
            var ok = true
            do { try await withSharingGate { try await ps.leave(id) }; sharingError = nil } catch { sharingError = Self.message(for: error); ok = false }
            if sharedCompletion?.streakID == id { sharedCompletion = nil }
            return ok
        }
        deleteSharedStreak(id)
        return true
    }

    @MainActor
    func endSharedStreak(_ id: UUID) async {
        if let ps = publicSync, sharedStreak(id)?.pub != nil {
            do { try await withSharingGate { try await ps.end(id) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
        }
    }

    @MainActor
    func removeFromSharedStreak(_ id: UUID, user: UserID) async {
        if let ps = publicSync, sharedStreak(id)?.pub != nil {
            do { try await withSharingGate { try await ps.remove(id, user: user) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
        }
    }

    @MainActor
    func forgetSharedStreak(_ id: UUID) async {
        if let ps = publicSync, sharedStreak(id)?.pub != nil { await withSharingGate { try? await ps.leave(id) }; return }
        deleteSharedStreak(id)
    }

    private var inactiveWindow: Int { ResultIndex.inactiveAfterDays }
}
