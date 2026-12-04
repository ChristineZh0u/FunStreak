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

    /// Whether this habit setup can be a shared streak in v1: no sleep habits (Q5), and daily, weekdays, every-N or
    /// weekly (month and year stay in the model but are not offered, §15 #19).
    static func canShare(_ schedule: Schedule, sleep: Bool) -> Bool {
        guard !sleep else { return false }
        if case .timesPerPeriod(let p, _) = schedule { return p == .week }
        return true
    }

    func sharedStreak(_ id: UUID) -> SharedStreak? { data.sharedStreaks.first { $0.id == id } }

    /// The shared streak a habit is linked to (one per habit in v1).
    func sharedStreak(linkedTo habit: Habit.ID) -> SharedStreak? {
        data.sharedStreaks.first { s in s.members.contains { $0.memberID == AppData.meID && $0.habitID == habit && $0.leftDay == nil } }
    }

    /// Makes a shared streak from one of my habits: the goal copies its name, emoji and schedule. I am the creator.
    /// Starts at 0 whatever my personal streak is. Returns nil when the habit cannot be shared or is already linked.
    @discardableResult
    func createSharedStreak(habit id: Habit.ID, startDay: LocalDay) -> SharedStreak? {
        guard let h = habit(id), Self.canShare(h.schedule, sleep: h.sleep != nil), sharedStreak(linkedTo: id) == nil else { return nil }
        let today = todayKey
        let goal = SharedStreakGoal(name: Limits.clean(h.name, max: 40), emoji: h.emoji, schedule: h.schedule.validated(),
                                    startDay: max(startDay, today), firstWeekday: calendar.firstWeekday)
        let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: displayName, habitID: id, joinDay: today,
                                    isCreator: true, timeZoneID: timeZone.identifier, heartbeatDays: [today])
        let s = SharedStreak(id: UUID(), goal: goal, members: [me], createdDay: today)
        commit { $0.sharedStreaks.append(s) }
        return s
    }

    /// My own row is always "present" on my phone (my heartbeat is this app open).
    private func withMyPresence(_ s: SharedStreak) -> SharedStreak {
        var copy = s
        let today = todayKey
        for i in copy.members.indices where copy.members[i].memberID == AppData.meID {
            let from = max(copy.members[i].joinDay.adding(-inactiveWindow), today.adding(-Limits.heartbeatDays))
            if from <= today { copy.members[i].heartbeatDays.formUnion((0...from.days(to: today)).map { from.adding($0) }) }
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
              sharedStreak(linkedTo: habit) == nil else { return }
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
        while sharingBusy { try? await Task.sleep(for: .milliseconds(100)) }
        sharingBusy = true
        defer { sharingBusy = false }
        return try await body()
    }

    /// Puts a shared streak I created into iCloud, so I can invite people.
    @MainActor
    func shareSharedStreak(_ id: UUID) async {
        guard let shared = sharedSharing else { return }
        do { try await withSharingGate { try await shared.share(id) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
    }

    @MainActor
    @discardableResult
    func inviteToSharedStreak(_ id: UUID, lookup: String) async -> UserID? {
        guard let shared = sharedSharing else { return nil }
        do {
            let user = try await withSharingGate { try await shared.invite(id, lookup: lookup.trimmingCharacters(in: .whitespacesAndNewlines)) }
            sharingError = nil
            return user
        } catch {
            sharingError = Self.message(for: error)
            return nil
        }
    }

    /// A tapped shared-streak invitation: accept the hub, then show the join sheet.
    @MainActor
    func acceptSharedInvite(url: URL) async {
        guard let shared = sharedSharing else { sharingError = Self.message(for: BackendError.notSignedIn); return }
        do { pendingSharedJoin = try await shared.accept(url); sharingError = nil } catch { sharingError = Self.message(for: error) }
    }

    /// The join sheet's answer: link this habit (or a new one made from the goal, when `habit` is nil).
    @MainActor
    func finishSharedJoin(linking habit: Habit.ID?) async {
        guard let p = pendingSharedJoin, let shared = sharedSharing else { return }
        let id: Habit.ID
        if let habit { id = habit } else {
            let h = Habit(name: p.goal.name, emoji: p.goal.emoji, schedule: p.goal.schedule)
            upsertHabit(h)
            id = h.id
        }
        do {
            try await withSharingGate { try await shared.join(p, habit: id) }
            pendingSharedJoin = nil                               // only once the join worked (review M4b #6)
            openSharedID = p.streakID                             // Today opens it
            sharingError = nil
        } catch { sharingError = Self.message(for: error); return }
        await syncGroups(force: true)
    }

    /// The person closed the join sheet: give the invitation back.
    @MainActor
    func cancelSharedJoin() async {
        guard let p = pendingSharedJoin else { return }
        pendingSharedJoin = nil
        await sharedSharing?.cancel(p)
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
        let role: RemoteGroup.Role? = s.cloud.map { $0.isOwner ? .owner : .member }
        return GroupActions.buttons(role: role, acceptedOthers: others, pendingInvites: s.cloud?.invitedNames.count ?? 0,
                                    ended: s.endedDay != nil)
    }

    @MainActor
    func leaveSharedStreak(_ id: UUID) async {
        if let ps = publicSync, sharedStreak(id)?.pub != nil {
            do { try await withSharingGate { try await ps.leave(id) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
            if sharedCompletion?.streakID == id { sharedCompletion = nil }
            return
        }
        if let shared = sharedSharing, sharedStreak(id)?.cloud != nil {
            do { try await withSharingGate { try await shared.leave(id) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
        } else {
            deleteSharedStreak(id)
        }
    }

    @MainActor
    func endSharedStreak(_ id: UUID) async {
        if let ps = publicSync, sharedStreak(id)?.pub != nil {
            do { try await withSharingGate { try await ps.end(id) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
            return
        }
        guard let shared = sharedSharing else { return }
        do { try await withSharingGate { try await shared.end(id) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
    }

    @MainActor
    func removeFromSharedStreak(_ id: UUID, user: UserID) async {
        if let ps = publicSync, sharedStreak(id)?.pub != nil {
            do { try await withSharingGate { try await ps.remove(id, user: user) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
            return
        }
        guard let shared = sharedSharing else { return }
        do { try await withSharingGate { try await shared.remove(id, user: user) }; sharingError = nil } catch { sharingError = Self.message(for: error) }
    }

    @MainActor
    func forgetSharedStreak(_ id: UUID) async {
        if let ps = publicSync, sharedStreak(id)?.pub != nil { await withSharingGate { try? await ps.leave(id) }; return }
        if let shared = sharedSharing { await shared.forget(id) } else { deleteSharedStreak(id) }
    }

    private var inactiveWindow: Int { ResultIndex.inactiveAfterDays }
}
