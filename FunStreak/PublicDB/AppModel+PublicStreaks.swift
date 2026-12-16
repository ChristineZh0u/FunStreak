import Foundation

/// Plan B P5: the app side of public-DB shared streaks (docs/PUBLIC_DB_PLAN.md, D1-D3). New shares go to the public
/// database; streaks from the old CKShare builds keep their old path until the clean-up milestone (P7).
extension AppModel {
    /// The invite text the share sheet sends (D2: funstreak:// only, so it says what to do without the app).
    static func inviteMessage(name: String, link: JoinLink) -> String {
        let url = link.url.absoluteString
        return tr("Join my shared streak “\(name)” on Fun Streak. Open this link on your iPhone: \(url)  Don't have the app yet? Get Fun Streak: \(Self.appPageURL)")
    }

    /// Where a friend without the app goes (the support page; the App Store link replaces it after release).
    static let appPageURL = "https://christinezh0u.github.io/funstreak-support/"

    /// Why this habit cannot count for the group being joined, or nil when it can. A habit may already be in other groups
    /// (one check-in counts for each); it must have a compatible schedule (daily with daily, the same weekdays, weekly with
    /// weekly, the same every-N), and a Screen Time limit habit stays personal.
    func joinLinkProblem(habit: Habit.ID, goal: SharedStreakGoal) -> String? {
        guard let h = self.habit(habit) else { return nil }
        return SharedStreakPeriods.isCompatible(h, goal) ? nil : tr("This habit has a different schedule. Make a new habit for this group.")
    }

    var hasPublicStreaks: Bool { data.sharedStreaks.contains { $0.pub != nil } }

    /// An invite link from a tap (funstreak://) or a paste: open the invite and show the join sheet.
    @MainActor
    func openJoinLink(_ link: JoinLink) async {
        guard let ps = publicSync else { joinError = SharingTexts.joinNeedsICloud; return }
        await refreshCloudStatus()
        guard canShare else { joinError = SharingTexts.joinNeedsICloud; return }
        do {
            pendingPublicJoin = try await ps.openInvite(link)
            joinError = nil
        } catch {
            joinError = Self.message(for: error)
        }
    }

    /// Pasted text (the whole message is fine). False when there is no invite link in it.
    @MainActor
    @discardableResult
    func openPastedInvite(_ text: String) async -> Bool {
        guard let link = JoinLink.parse(text: text) else { joinError = SharingTexts.noInviteLinkInText; return false }
        await openJoinLink(link)
        return true
    }

    /// The join sheet's answer: ask the owner, counting this habit (or a new one made from the goal).
    @MainActor
    /// - myTarget: D7, my own count for a new habit on a times-per-period goal (nil: the goal's).
    func finishPublicJoin(linking habit: Habit.ID?, myTarget: Int? = nil) async {
        guard let p = pendingPublicJoin, let ps = publicSync else { return }
        if let habit, let problem = joinLinkProblem(habit: habit, goal: p.goal) { joinError = problem; return }
        let id: Habit.ID
        if let habit { id = habit } else {
            var schedule = p.goal.schedule
            if let t = myTarget, case .timesPerPeriod(let per, _) = schedule { schedule = .timesPerPeriod(per, min(max(t, 1), Schedule.maxTimes(per))) }
            let h = Habit(name: p.goal.name, emoji: p.goal.emoji, schedule: schedule)
            upsertHabit(h)
            id = h.id
        }
        do {
            try await withSharingGate { try await ps.requestJoin(p, habit: id) }
            await queueNotifyPrompt(.joiner)                 // shown when the join sheet has closed
            pendingPublicJoin = nil
            openSharedID = p.streakID
            joinError = nil
        } catch {
            // A habit made for this join goes again, so "Try again" does not leave a second copy (it has no check-ins yet).
            if habit == nil { deleteHabit(id) }
            joinError = Self.message(for: error)
        }
    }

    /// Owner: Yes or No to one join request (D1).
    @MainActor
    func answerJoinRequest(_ id: UUID, user: UserID, yes: Bool) async {
        guard let ps = publicSync else { return }
        do { try await withSharingGate { try await ps.answer(id, request: user, yes: yes) }; sharingError = nil }
        catch { sharingError = Self.message(for: error) }
    }

    /// Owner: the link to share (puts the streak on the public DB first if needed).
    @MainActor
    func publicInviteLink(_ id: UUID) async throws -> JoinLink {
        guard let ps = publicSync else { throw StepFailure(step: .account, error: BackendError.notSignedIn) }
        if sharedStreak(id)?.pub == nil {
            try await withSharingGate { try await ps.share(id) }
            await queueNotifyPrompt(.owner)                  // shown when the invite sheet has closed
        }
        return try ps.link(id)
    }

    /// Owner: "Reset invite link" (P6). The old link stops working; nil when it failed (the error is shown).
    @MainActor
    func resetPublicInviteLink(_ id: UUID) async -> JoinLink? {
        guard let ps = publicSync else { return nil }
        do {
            let link = try await withSharingGate { try await ps.resetInviteLink(id) }
            sharingError = nil
            return link
        } catch {
            sharingError = Self.message(for: error)
            return nil
        }
    }

    /// Reconcile every public-DB streak (called from `syncGroups`).
    @MainActor
    func syncPublicStreaks(first: Set<UUID> = []) async {
        guard let ps = publicSync, hasPublicStreaks, remoteConfig?.syncEnabled != false, !UITestSeed.active || Self.realSyncInDemo else { return }
        let failures = await withSharingGate { await ps.reconcileAll(first: first) }
        let realEntry = failures.first { _, e in
            if Self.isCancellation(e) { return false }              // our own cancel is never a banner
            if let b = e as? BackendError { return !b.isTransient && b != .notSignedIn }
            if let s = e as? StepFailure, let b = s.error as? BackendError { return !b.isTransient && b != .notSignedIn }
            return true
        }
        if let (id, real) = realEntry { sharingError = Self.message(for: real); sharingDetail = DebugReport.describe(real); sharingErrorStreak = id }
        else { sharingError = nil; sharingDetail = nil; sharingErrorStreak = nil }      // a good refresh clears a stale error
    }

    /// The Debug friend demo syncs for real (on its in-memory store); every other UI-test seed never does.
    static var realSyncInDemo: Bool {
        #if DEBUG
        return DebugFriendDemo.active
        #else
        return false
        #endif
    }

    /// A cancelled call (a Swift cancel, or CloudKit's code 20) is not a failure the person should see.
    static func isCancellation(_ e: Error) -> Bool {
        if e is CancellationError { return true }
        if let s = e as? StepFailure { return isCancellation(s.error) }
        if let b = e as? BackendError, case .other(let text) = b { return text == "CKError 20" }
        return (e as NSError).domain == "CKErrorDomain" && (e as NSError).code == 20
    }

    /// "Check for requests" and pull-to-refresh on the group screen: sync now, even when the last sync was seconds ago.
    @MainActor
    func checkForRequests() async { await syncGroups(force: true) }

    /// What the detail screen says about my place in a public-DB streak, or nil when I am simply in.
    func publicStateNote(_ s: SharedStreak) -> String? {
        guard let pub = s.pub else { return nil }
        if publicSync?.otherAccountStreaks.contains(s.id) == true { return SharingTexts.otherAccount }
        let owner = s.members.first { $0.userID == pub.ownerUserID }?.name ?? pub.ownerName ?? tr("the owner")
        switch pub.joinState {
        case .requested: return tr("Waiting for \(owner) to let you in.")
        case .declined: return tr("\(owner) did not let you in. You can remove it from this phone.")
        case .removed: return tr("You were taken out of this shared streak. Your own habit and streak stay.")
        case .leaving, .joined, .ended: return nil
        }
    }
}
