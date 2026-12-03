import Foundation

/// Deterministic state for UI tests, chosen by the `-uiTestSeed <name>` launch argument. Returns an in-memory
/// repository so a UI test never touches (or depends on) the on-disk file. Nil in normal runs.
enum UITestSeed {
    static func repositoryIfRequested() -> FunStreakRepository? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-uiTestSeed"), i + 1 < args.count else { return nil }
        let name = args[i + 1]
        let repo = InMemoryRepository()
        try? repo.save(data(for: name))
        return repo
    }

    /// `-uiTestJoin`: open the join sheet for a pretend invitation (nothing reaches iCloud: UI tests run without it).
    static func pendingJoinIfRequested() -> PendingSharedJoin? {
        guard ProcessInfo.processInfo.arguments.contains("-uiTestJoin") else { return nil }
        let today = LocalDay(Date(), in: .current)
        let goal = SharedStreakGoal(name: "Walk", emoji: "🚶", schedule: .daily, startDay: today.adding(-5),
                                    firstWeekday: Calendar.current.firstWeekday)
        return PendingSharedJoin(streakID: UUID(), goal: goal, createdDay: today.adding(-5),
                                 hub: ZoneRef(name: "ss-hub-preview", owner: "owner"), hubURL: URL(string: "https://example.com/share")!,
                                 creatorUserID: nil)
    }

    private static func data(for name: String) -> AppData {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let today = LocalDay(Date(), in: cal.timeZone)
        func results(_ habit: Habit.ID, days: Int) -> [DayResult] {
            (0..<days).map { DayResult(memberID: AppData.meID, habitID: habit, day: today.adding(-$0),
                                       status: .done, updatedAt: Date(), timeZoneID: cal.timeZone.identifier) }
        }
        switch name {
        case "empty":
            return AppData()
        case "one":
            // One daily habit done on the 4 days before today (today not yet done), so the streak is 4 and a
            // Complete button shows; completing today makes it 5.
            let h = Habit(name: "Exercise", emoji: "🏃")
            return AppData(habits: [h], groups: [], results: results(h.id, days: 5).filter { $0.day < today })
        case "many":
            let a = Habit(name: "Exercise", emoji: "🏃")
            let b = Habit(name: "Read", emoji: "📚")
            let c = Habit(name: "Water", emoji: "💧")
            var r = results(a.id, days: 10).filter { $0.day < today }   // Exercise: 9-day streak into today
            r += results(b.id, days: 3).filter { $0.day < today }        // Read: shorter
            r += results(c.id, days: 1)                                  // Water: done today
            var data = AppData(habits: [a, b, c], groups: [], results: r)
            data.earnedMilestones = [a.id.uuidString: [7]]               // Exercise's 7 already earned this run
            data.earnedRunStart = [a.id.uuidString: today.adding(-9)]
            data.saveBalance = 2
            data.savesInitialized = true
            return data
        case "campfire":
            // Screenshot seed like the mockup: Read done today (24, best 37), Gym 2 of 3 this week, Water not done yet,
            // and no group (people-groups are gone).
            let read = Habit(name: "Read", emoji: "📖")
            let gym = Habit(name: "Gym", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3))
            let water = Habit(name: "Water", emoji: "💧")
            var r = results(read.id, days: 24)
            r += (30..<67).map { DayResult(memberID: AppData.meID, habitID: read.id, day: today.adding(-$0), status: .done,
                                           updatedAt: Date(), timeZoneID: cal.timeZone.identifier) }
            r += results(water.id, days: 8).filter { $0.day < today }
            var weekStart = today
            while weekStart.weekday != cal.firstWeekday { weekStart = weekStart.adding(-1) }
            // Three times in each of the 8 weeks before this one (an 8 week streak).
            let gymDays = (1...8).flatMap { k in [0, 2, 4].map { weekStart.adding(-7 * k + $0) } }
            r += gymDays.map { DayResult(memberID: AppData.meID, habitID: gym.id, day: $0, status: .done, updatedAt: Date(),
                                         timeZoneID: cal.timeZone.identifier) }
            r += [weekStart, weekStart.adding(1)].filter { $0 < today }.map {
                DayResult(memberID: AppData.meID, habitID: gym.id, day: $0, status: .done, updatedAt: Date(), timeZoneID: cal.timeZone.identifier)
            }
            var data = AppData(habits: [read, gym, water], groups: [], results: r)
            data.saveBalance = 2
            data.savesInitialized = true
            return data
        case "shared":
            // A shared streak with one pretend friend (placeholder name) who already did today: completing Read on
            // Today completes it for everyone and shows the banner.
            let read = Habit(name: "Read", emoji: "📖")
            let water = Habit(name: "Water", emoji: "💧")
            let samHabit = UUID()
            let started = today.adding(-12)
            let tz = cal.timeZone.identifier
            let sam = SharedStreakMember(memberID: UUID(), userID: nil, name: "Sam", habitID: samHabit, joinDay: started,
                                         timeZoneID: tz, heartbeatDays: Set((0...12).map { today.adding(-$0) }))
            let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Me", habitID: read.id, joinDay: started,
                                        isCreator: true, timeZoneID: tz)
            let goal = SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: started, firstWeekday: cal.firstWeekday)
            var r = results(read.id, days: 13).filter { $0.day < today }
            r += (0...12).map { DayResult(memberID: sam.memberID, habitID: samHabit, day: today.adding(-$0), status: .done,
                                          updatedAt: Date(), timeZoneID: tz) }
            r += results(water.id, days: 4)
            var data = AppData(habits: [read, water], groups: [], results: r)
            data.sharedStreaks = [SharedStreak(id: UUID(), goal: goal, members: [me, sam], createdDay: started)]
            data.savesInitialized = true
            return data
        case "save":
            // Done on 7 consecutive days ending the day before yesterday (streak 7 -> 1 save), yesterday MISSED.
            // On open, the missed-day sheet offers "Use a streak save".
            let h = Habit(name: "Exercise", emoji: "🏃")
            let r = (2...8).map { DayResult(memberID: AppData.meID, habitID: h.id, day: today.adding(-$0),
                                            status: .done, updatedAt: Date(), timeZoneID: cal.timeZone.identifier) }
            var data = AppData(habits: [h], groups: [], results: r)
            data.earnedMilestones = [h.id.uuidString: [7]]       // the 7 was earned in the run starting 8 days ago
            data.earnedRunStart = [h.id.uuidString: today.adding(-8)]
            data.saveBalance = 1
            data.savesInitialized = true
            return data
        default:
            return AppData()
        }
    }
}
