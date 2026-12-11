import Foundation

/// Deterministic state for UI tests, chosen by the `-uiTestSeed <name>` launch argument. Returns an in-memory
/// repository so a UI test never touches (or depends on) the on-disk file. Nil in normal runs.
enum UITestSeed {
    /// True when a UI-test seed is running. Its fake streaks hold no keys, so a real sync would only show a false error.
    static var active: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestSeed") }

    static func repositoryIfRequested() -> FunStreakRepository? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-uiTestSeed"), i + 1 < args.count else { return nil }
        let name = args[i + 1]
        let repo = InMemoryRepository()
        var d = data(for: name)
        d.dayStartFrom = .distantPast
        try? repo.save(d)
        return repo
    }

    private static func data(for name: String) -> AppData {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let today = DayClock.day(for: Date(), in: cal.timeZone)          // the 4 AM day (the seed stamps the switch in the past)
        func results(_ habit: Habit.ID, days: Int) -> [DayResult] {
            (0..<days).map { DayResult(memberID: AppData.meID, habitID: habit, day: today.adding(-$0),
                                       status: .done, updatedAt: Date(), timeZoneID: cal.timeZone.identifier) }
        }
        #if DEBUG
        if name == "demo" { return DemoSeed.data(today: today, tz: cal.timeZone) }      // Debug only (DemoSeed.swift)
        #endif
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
        case "needs":
            // A shared streak with nobody else in it yet: the Today banner says so (no card of its own).
            let read = Habit(name: "Read", emoji: "📖")
            let water = Habit(name: "Water", emoji: "💧")
            let started = today.adding(-2)
            let me = SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Me", habitID: read.id, joinDay: started,
                                        isCreator: true, timeZoneID: cal.timeZone.identifier)
            let goal = SharedStreakGoal(name: "Read", emoji: "📖", schedule: .daily, startDay: started, firstWeekday: cal.firstWeekday)
            var data = AppData(habits: [read, water], groups: [], results: results(water.id, days: 3))
            data.sharedStreaks = [SharedStreak(id: UUID(), goal: goal, members: [me], createdDay: started)]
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
        case "feed", "activity":
            // Feed (1.1): a public-DB shared streak with a placeholder friend, Sam, who checked in on 3 days and reached 7.
            let read = Habit(name: "Read", emoji: "📖")
            let tz = cal.timeZone.identifier
            let started = today.adding(-10)
            let sam = SharedStreakMember(memberID: UUID(), userID: "_sam", name: "Sam", habitID: UUID(), joinDay: started,
                                         timeZoneID: tz, heartbeatDays: Set((0...10).map { today.adding(-$0) }))
            let me = SharedStreakMember(memberID: AppData.meID, userID: "_me", name: "Me", habitID: read.id, joinDay: started,
                                        isCreator: true, timeZoneID: tz)
            var s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily, startDay: started,
                                                                    firstWeekday: cal.firstWeekday),
                                 members: [me, sam], createdDay: started)
            var pub = PublicShare(myUserID: "_me", ownerUserID: "_me", ownerSigningKey: Data(count: 32), joinTag: "seed",
                                  joinState: .joined, myRecordName: "seed")
            pub.roster = [PublicMember(userID: "_me", name: "Me", signingKey: Data(count: 32), agreementKey: Data(count: 32), state: .approved,
                                       joinedAt: Date(), joinDay: started, timeZoneID: tz),
                          PublicMember(userID: "_sam", name: "Sam", signingKey: Data(repeating: 1, count: 32), agreementKey: Data(count: 32),
                                       state: .approved, joinedAt: Date(), joinDay: today.adding(-2), timeZoneID: tz)]
            s.pub = pub
            s.feedMarks = ["_sam": FeedMarks(cur: 7, best: 7, marks: [.init(kind: "m", n: 7, day: today.adding(-1))])]
            var r = results(read.id, days: 3).filter { $0.day < today }
            r += (0...2).map { DayResult(memberID: sam.memberID, habitID: sam.habitID, day: today.adding(-$0), status: .done,
                                         updatedAt: Date(), timeZoneID: tz) }
            if name == "activity" {
                // Sam liked my check-in of yesterday and of the day before; his comment is added in `FunStreakApp.makeModel`.
                for back in [1, 2] {
                    let day = today.adding(-back)
                    let key = FeedKey.make(s.id, .checkin, user: "_me", stint: 0, day: day, n: 0, unit: .day)
                    s.reactions["_sam", default: [:]][key] = FeedLike(on: true, v: back, at: Date().addingTimeInterval(-Double(back) * 3600), itemDay: day)
                }
            }
            var data = AppData(habits: [read], groups: [], results: r)
            data.sharedStreaks = [s]
            data.savesInitialized = true
            return data
        default:
            return AppData()
        }
    }
}
