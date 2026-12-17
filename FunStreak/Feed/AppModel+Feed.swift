import Foundation

/// Feed F1/F2: the app side of the Feed (docs/FEED_PLAN.md v2).
extension AppModel {
    /// My milestone facts for one habit, recomputed from my full local history (v2 #5).
    func feedMarks(habit: Habit.ID) -> FeedMarks {
        var marks = FeedMarks.make(today: todayKey) { day in streakAsOf(habit: habit, day: day) }
        // A sleep night after "Going to bed" counts only after waking and the phone check: friends see the flame now and the
        // number later, so say so (no reason for a failed night is ever sent).
        if isSleepWaiting(habit: habit) { marks.pending = "sleep" }
        return marks
    }

    /// A sleep habit that went to bed and whose night is not settled yet.
    func isSleepWaiting(habit: Habit.ID) -> Bool {
        guard self.habit(habit)?.sleep != nil, isCheckedInToday(habit: habit) else { return false }
        return sleepStatus(habit: habit) == .pending
    }

    /// Why someone's streak number is behind their flame, by member: mine from my phone, theirs from their published marks.
    func memberPending(_ s: SharedStreak) -> [UUID: String] {
        var out: [UUID: String] = [:]
        let index = ResultIndex.index(data.results)
        for m in s.members where m.leftDay == nil {
            if m.memberID == AppData.meID { if isSleepWaiting(habit: m.habitID) { out[m.memberID] = "sleep" } }
            else if let u = m.userID {
                if let p = s.feedMarks[u]?.pending { out[m.memberID] = p }
                // Their day is already tomorrow (a time zone ahead, or an older build whose day starts at midnight): the
                // check-in is in my Feed under Today, but counts for the group's next day. Say so on the row. Up to 2 days:
                // UTC+14 against my 4 AM day, before 4 AM here, is 2 days ahead (seen in the simulator).
                if case .timesPerPeriod = s.goal.schedule {} else if (1...2).contains(where: {
                    index[ResultIndex.Key(memberID: m.memberID, habitID: m.habitID, day: todayKey.adding($0))]?.isSuccess == true
                }) {
                    out[m.memberID] = "ahead"
                }
            }
        }
        return out
    }

    /// Every Feed item across my shared streaks, newest day first.
    var feedItems: [FeedItem] {
        var myMarks: [UUID: FeedMarks] = [:]
        var photos: [UUID: [SharedPhoto]] = [:]
        for s in data.sharedStreaks where s.pub != nil {
            if let me = s.members.last(where: { $0.memberID == AppData.meID }), habit(me.habitID) != nil {
                myMarks[s.id] = feedMarks(habit: me.habitID)
            }
            photos[s.id] = visiblePhotos(s)
        }
        return FeedBuilder.items(.init(streaks: data.sharedStreaks, results: data.results, myMarks: myMarks, photos: photos,
                                       hidden: Set(data.hiddenPhotoCreators), today: todayKey, meName: tr("You"), rules: sharedRules,
                                       personal: personalIndex.filter { p in habit(p.habitID) != nil },
                                       seen: data.feedFirstSeen))
    }

    /// After a sync: note when each item was first seen here (old keys go). The very first time, nothing counts as new.
    func noteFeedItems() {
        let keys = Set(feedItems.map(\.id))
        let t = currentTime
        commit { d in
            var seen = d.feedFirstSeen.filter { keys.contains($0.key) }
            for k in keys where seen[k] == nil { seen[k] = t }
            d.feedFirstSeen = seen
            if d.feedSeenAt == nil { d.feedSeenAt = t }
        }
    }

    /// Items first seen after the Feed was last looked at (the tab badge).
    var feedNewCount: Int {
        guard let seenAt = data.feedSeenAt else { return 0 }
        return data.feedFirstSeen.values.filter { $0 > seenAt }.count
    }

    func markFeedSeen() { commit { $0.feedSeenAt = currentTime } }

    // MARK: Likes (F3/F4)

    /// Pull to refresh, first open, back after 60 s: the normal sync, then everyone's likes (1 + N queries per streak).
    @MainActor
    func refreshFeed(poller: Bool = false, first: Set<UUID> = []) async {
        syncFirst.formUnion(first)
        // Owned by the model and shared: a second pull joins the first instead of cancelling it.
        if let run = feedRun { await run.value; return }
        let token = UUID()
        feedToken = token
        let run = Task { @MainActor [weak self] in
            guard let self else { return }
            await syncGroups(force: true, first: syncFirst)
            if let ps = publicSync {
                ps.skipMissingLimit = !poller                       // a pull, a push or opening the Feed asks old-build people too
                defer { ps.skipMissingLimit = false }
                await withSharingGate {
                    let all = data.sharedStreaks.filter { $0.pub != nil }
                    for s in all.filter({ first.contains($0.id) }) + all.filter({ !first.contains($0.id) }) {
                        await ps.readReactions(s.id)
                        await ps.readComments(s.id)
                    }
                }
                commentsReadThisLaunch = true
            }
            feedRefreshedAt = currentTime
            await notifyAboutActivity()
            if feedToken == token { feedRun = nil }
        }
        feedRun = run
        Task { @MainActor [weak self] in                         // watchdog, as for the sync
            try? await Task.sleep(for: .seconds(Self.syncWatchdog + 30))
            guard let self, feedToken == token, feedRun != nil else { return }
            run.cancel(); feedRun = nil
        }
        await run.value
    }

    /// A silent push: pushes that arrive within a few seconds of each other (every like and comment of a busy streak) share ONE refresh.
    @MainActor
    func refreshForPush(subscription: String? = nil) async {
        if let sid = subscription, let ps = publicSync { pushFirst.formUnion(ps.streakIDs(forSubscription: sid)) }
        if pushRun == nil {
            pushRun = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.pushCoalesce))
                guard let self else { return }
                pushRun = nil
                let first = pushFirst
                pushFirst = []
                await refreshFeed(first: first)                    // the pushed group first; the Feed updates in place
            }
        }
        await pushRun?.value
    }
    /// Pushes within this many seconds share one refresh (a burst of likes); short, so one check-in shows almost at once.
    static let pushCoalesce: TimeInterval = 2

    /// Can I nudge this person now (in the group, not me, not hidden, not done today, not on a break, not nudged today)?
    func canNudge(_ s: SharedStreak, member m: SharedStreakMember) -> Bool {
        guard let user = m.userID, m.leftDay == nil, let ps = publicSync, ps.canNudge(s.id, user: user) else { return false }
        let row = sharedStatus(s).currentPeriod?.progress.first { $0.memberID == m.memberID }
        guard let row, row.state == .active, !row.met else { return false }
        // Already checked in on their own (later) day: a nudge would ask for something they did.
        return memberPending(s)[m.memberID] != "ahead"
    }

    func nudgedToday(_ s: SharedStreak, user: UserID?) -> Bool {
        guard let user, let pub = s.pub else { return false }
        return pub.myNudges[user] == todayKey
    }

    /// Sends a nudge with my next reactions save (same path as a like).
    @MainActor
    func nudge(_ s: SharedStreak, member m: SharedStreakMember) {
        guard canNudge(s, member: m), let user = m.userID, let ps = publicSync, ps.nudge(s.id, user: user) else { return }
        objectWillChange.send()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.withSharingGate { try? await ps.saveReactions(s.id) }
        }
    }

    /// My heart on an item: shown at once, sent 0.5 s after the last tap (taps in between are one save).
    @MainActor
    func toggleLike(_ item: FeedItem) {
        guard let ps = publicSync else { return }
        objectWillChange.send()
        ps.toggleLike(item.streakID, item: item.id, itemDay: item.day)
        likeSaveTask?.cancel()
        likeSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))      // the last tap wins: one write
            guard !Task.isCancelled, let self, let ps = self.publicSync else { return }
            for s in self.data.sharedStreaks where s.pub?.reactPending == true {
                await self.withSharingGate { try? await ps.saveReactions(s.id) }
            }
        }
    }

    func likers(_ item: FeedItem) -> [UserID] { publicSync?.likers(item.streakID, item: item.id) ?? [] }
    func iLike(_ item: FeedItem) -> Bool { sharedStreak(item.streakID)?.pub?.myLikes[item.id]?.on == true }
    func likePending(_ item: FeedItem) -> Bool {
        guard let pub = sharedStreak(item.streakID)?.pub else { return false }
        return pub.reactPending && pub.myLikes[item.id] != nil
    }
    /// Why a heart or a comment cannot be used right now, in plain words (nil when they can).
    func socialBlock(_ item: FeedItem) -> String? {
        guard !canLike(item) else { return nil }
        guard let pub = sharedStreak(item.streakID)?.pub else { return tr("This streak was made with an older version. Make a new shared streak to use likes and comments.") }
        switch pub.joinState {
        case .requested: return tr("You can like and comment after the owner lets you in.")
        case .removed: return tr("You were taken out of this shared streak.")
        case .ended: return tr("This shared streak has ended.")
        case .declined, .leaving: return tr("You are not in this shared streak.")
        case .joined: return tr("Likes and comments need iCloud. Sign in to iCloud in Settings.")
        }
    }

    func canLike(_ item: FeedItem) -> Bool { publicSync != nil && sharedStreak(item.streakID)?.pub?.joinState == .joined }

    func likerNames(_ item: FeedItem) -> [String] {
        guard let s = sharedStreak(item.streakID), let pub = s.pub else { return [] }
        return likers(item).map { u in u == pub.myUserID ? tr("You") : (pub.roster.last { $0.userID == u }.map { Limits.clean($0.name, max: 40) } ?? tr("Friend")) }
    }
}
