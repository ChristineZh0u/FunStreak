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
}
