import Foundation

/// Feed F1/F2: the app side of the Feed (docs/FEED_PLAN.md v2).
extension AppModel {
    /// My milestone facts for one habit, recomputed from my full local history (v2 #5).
    func feedMarks(habit: Habit.ID) -> FeedMarks {
        FeedMarks.make(today: todayKey) { day in streakAsOf(habit: habit, day: day) }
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
                                       hidden: Set(data.hiddenPhotoCreators), today: todayKey, meName: tr("You"), rules: sharedRules))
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
}
