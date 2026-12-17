import UIKit
#if DEBUG
import Foundation

/// Debug-only example data: `-uiTestSeed demo` (Debug builds only, never Release / TestFlight). An in-memory file and a
/// local fake public database: no iCloud, no CloudKit, no real accounts. Two shared streaks with placeholder friends
/// (Mia, Kai, Sam, Lena), check-ins, a milestone, notes, likes and comments, and one shared sleep habit.
enum DemoSeed {
    static let friends: [(id: UserID, name: String)] = [("_mia", "Mia"), ("_kai", "Kai"), ("_sam", "Sam"), ("_lena", "Lena"), ("_ava", "Ava")]

    static func data(today: LocalDay, tz: TimeZone) -> AppData {
        let read = Habit(name: "Read 20 pages", emoji: "📖")
        let sleep = Habit(name: "Bed by 11", emoji: "😴", sleep: SleepSettings(bedtimeMinutes: 23 * 60, wakeMinutes: 7 * 60, thresholdMinutes: 10))
        let water = Habit(name: "Drink water", emoji: "💧")
        let gym = Habit(name: "Work out", emoji: "🏋️", schedule: .timesPerPeriod(.week, 3))
        let started = today.adding(-12)
        var results: [DayResult] = []
        var exceptions: [StreakException] = []
        func done(_ member: UUID, _ habit: Habit.ID, _ back: [Int], status: ResultStatus = .done, settled: Bool = false) {
            for b in back {
                var r = DayResult(memberID: member, habitID: habit, day: today.adding(-b), status: status, updatedAt: Date(), timeZoneID: tz.identifier)
                r.settled = settled
                results.append(r)
            }
        }
        // My own history.
        done(AppData.meID, read.id, Array(0...9))
        done(AppData.meID, sleep.id, Array(1...5), status: .passed, settled: true)
        done(AppData.meID, water.id, [0, 1, 2, 4])
        let groupStart = started

        // Kai lives in a zone where his day ends in about 90 minutes, so the demo shows his hourglass (⌛) at any hour.
        let kaiZone: String = {
            let end = (today.adding(1).start(in: TimeZone(identifier: "UTC")!)).timeIntervalSince1970
            var offset = end - Date().timeIntervalSince1970 - 90 * 60
            offset = (offset / 900).rounded() * 900
            offset = min(max(offset, -12 * 3600), 14 * 3600)
            return TimeZone(secondsFromGMT: Int(offset)).map(\.identifier) ?? tz.identifier
        }()
        func streak(_ goalName: String, emoji: String, mine: Habit, days: [UserID: [Int]], status: ResultStatus = .done, settled: Bool = false,
                    schedule: Schedule = .daily, startDay: LocalDay? = nil, only: Set<UserID>? = nil,
                    targets: [UserID: Int] = [:], myTarget: Int? = nil) -> SharedStreak {
            let started = startDay ?? groupStart
            var members = [SharedStreakMember(memberID: AppData.meID, userID: "_me", name: "Me", habitID: mine.id, joinDay: started,
                                              isCreator: true, timeZoneID: tz.identifier,
                                              targets: [.init(from: started, target: myTarget ?? MemberTargets.target(of: schedule))])]
            var roster = [PublicMember(userID: "_me", name: "Me", signingKey: Data(count: 32), agreementKey: Data(count: 32), state: .approved,
                                       joinedAt: Date().addingTimeInterval(-12 * 86400), joinDay: started, timeZoneID: tz.identifier)]
            for (i, f) in friends.enumerated() where only?.contains(f.id) ?? true {
                var m = SharedStreakMember(memberID: UUID(), userID: f.id, name: f.name, habitID: UUID(), joinDay: started.adding(i),
                                           timeZoneID: f.id == "_kai" ? kaiZone : tz.identifier, heartbeatDays: Set((0...12).map { today.adding(-$0) }),
                                           targets: [.init(from: started.adding(i), target: targets[f.id] ?? MemberTargets.target(of: schedule))])
                m.avatar = [4, 2, 12, 9, 6, 29][i % 6]                     // fox, retriever, owl, polar bear, red panda, octopus
                members.append(m)
                roster.append(PublicMember(userID: f.id, name: f.name, signingKey: Data(repeating: UInt8(i + 1), count: 32),
                                           agreementKey: Data(count: 32), state: .approved,
                                           joinedAt: Date().addingTimeInterval(-Double(12 - i) * 86400 + Double(i) * 3600),
                                           joinDay: started.adding(i), timeZoneID: tz.identifier))
                done(m.memberID, m.habitID, days[f.id] ?? [], status: status, settled: settled)
            }
            var s = SharedStreak(id: UUID(), goal: SharedStreakGoal(name: goalName, emoji: emoji, schedule: schedule, rule: .majority, startDay: started,
                                                                    firstWeekday: Calendar.current.firstWeekday),
                                 members: members, createdDay: started)
            var pub = PublicShare(myUserID: "_me", ownerUserID: "_me", ownerSigningKey: Data(count: 32), joinTag: "demo-\(goalName)",
                                  joinState: .joined, myRecordName: "demo-\(goalName)")
            pub.roster = roster
            s.pub = pub
            return s
        }

        var readTogether = streak("Read Together", emoji: "📖", mine: read, days: [
            "_mia": Array(0...8), "_kai": [1, 2, 3, 5, 6, 7], "_sam": Array(0...10), "_lena": [1, 2, 3, 4], "_ava": Array(0...11)])
        // Mia 🔥 9, Sam 💯 100 (his habit is older than the group), Kai ⌛ (not yet, 3 in a row), Lena nothing (no streak).
        readTogether.feedMarks = ["_sam": FeedMarks(cur: 100, best: 100, marks: [.init(kind: "m", n: 100, day: today)]),
                                  "_mia": FeedMarks(cur: 9, best: 9, marks: []),
                                  "_kai": FeedMarks(cur: 3, best: 6, marks: []),
                                  "_ava": FeedMarks(cur: 99, best: 99, marks: [])]           // Ava 🔥 99: tomorrow shows 💯
        // Leo joined today: "Starts soon", counted for the group from tomorrow (D10). Not in the set today.
        var leo = SharedStreakMember(memberID: UUID(), userID: "_leo", name: "Leo", habitID: UUID(), joinDay: today,
                                     timeZoneID: tz.identifier, heartbeatDays: [today], targets: [.init(from: today, target: 1)])
        leo.avatar = 30                                                // axolotl
        readTogether.members.append(leo)
        readTogether.pub?.roster.append(PublicMember(userID: "_leo", name: "Leo", signingKey: Data(repeating: 9, count: 32),
                                                     agreementKey: Data(count: 32), state: .approved, joinedAt: Date().addingTimeInterval(-600),
                                                     joinDay: today, timeZoneID: tz.identifier))
        readTogether.photos = [
            SharedPhoto(userID: "_mia", day: today, name: "demo-img-dual", gen: 1, createdAt: Date().addingTimeInterval(-2 * 3600), rev: 1,
                        caption: "Finished chapter 3 on the bus 🚌", hasImage: true),
            SharedPhoto(userID: "_kai", day: today.adding(-1), name: "demo-n2", gen: 1, createdAt: Date().addingTimeInterval(-26 * 3600), rev: 1,
                        caption: "Short one today, but it counts!", hasImage: false),
            SharedPhoto(userID: "_ava", day: today, name: "demo-img-back", gen: 1, createdAt: Date().addingTimeInterval(-40 * 60), rev: 1,
                        caption: "Day 99 📚 one more for 100!", hasImage: true),
        ]
        var sleepTogether = streak("Bed by 11", emoji: "😴", mine: sleep, days: [
            "_mia": Array(1...5), "_kai": [1, 2, 4], "_sam": [1, 2, 3], "_lena": Array(1...6), "_ava": Array(1...6)], status: .passed, settled: true)
        sleepTogether.pub?.myNudges = ["_sam": today]          // "Nudged" next to Sam; Kai still shows the Nudge button

        // A weekly group, "Workout Crew": each person has their own target (me 3, Mia 3, Kai 2, Sam 4, Ava 3), mid-week
        // progress at any weekday, Ava has a break day (her target drops by 1) and Leo joined this week (counts from next week).
        let weekStart = Schedule.periodStart(.week, of: today, firstWeekday: Calendar.current.firstWeekday)
        let n = weekStart.days(to: today)                                  // days into this week (Monday = 0)
        func back(_ week: Int, _ k: Int) -> Int? { week == 0 && k > n ? nil : n - k + 7 * week }
        func days(_ thisWeek: [Int], past: [Int]) -> [Int] {
            thisWeek.compactMap { back(0, $0) } + (1...3).flatMap { w in past.compactMap { back(w, $0) } }
        }
        let gymStart = weekStart.adding(-21)
        done(AppData.meID, gym.id, days([0, 2], past: [0, 2, 4]))                               // 2 of 3 this week
        var workout = streak("Workout Crew", emoji: "🏋️", mine: gym, days: [
            "_mia": days([0, 1, 3], past: [0, 2, 4]),                                           // 3 of 3: on target
            "_kai": days([1, 4], past: [1, 3]),                                                 // 2 of 2: on target
            "_sam": days([0, 2], past: [0, 1, 3, 5]),                                           // 2 of 4
            "_ava": days([1], past: [1, 3, 5])],                                                // 1 of 3, minus the break day
            schedule: .timesPerPeriod(.week, 3), startDay: gymStart, only: ["_mia", "_kai", "_sam", "_ava"],
            targets: ["_mia": 3, "_kai": 2, "_sam": 4, "_ava": 3], myTarget: 3)
        workout.feedMarks = ["_mia": FeedMarks(cur: 4, best: 4, marks: []), "_kai": FeedMarks(cur: 4, best: 6, marks: []),
                             "_sam": FeedMarks(cur: 3, best: 4, marks: []), "_ava": FeedMarks(cur: 3, best: 3, marks: [])]
        if let ava = workout.members.first(where: { $0.userID == "_ava" }) {
            let breakDay = weekStart.adding(3)                                                    // Thursday off: Ava needs 2 this week
            exceptions.append(StreakException(habitID: ava.habitID, startDay: breakDay, endDay: breakDay, reason: .vacation, state: .approved,
                                              requestedAt: Date(), timeZoneID: tz.identifier, ownerID: ava.memberID))
        }
        var workoutLeo = SharedStreakMember(memberID: UUID(), userID: "_leo", name: "Leo", habitID: UUID(), joinDay: weekStart.adding(min(2, n)),
                                            timeZoneID: tz.identifier, heartbeatDays: [today], targets: [.init(from: weekStart, target: 2)])
        workoutLeo.avatar = 11                                                                    // deer
        workout.members.append(workoutLeo)
        workout.pub?.roster.append(PublicMember(userID: "_leo", name: "Leo", signingKey: Data(repeating: 9, count: 32),
                                                agreementKey: Data(count: 32), state: .approved, joinedAt: Date().addingTimeInterval(-86400),
                                                joinDay: workoutLeo.joinDay, timeZoneID: tz.identifier))

        // One habit in two groups (docs/MULTI_GROUP_HABIT_PLAN.md): "Bed by 11" also counts for "Work Friends".
        let workFriends = streak("Work Friends", emoji: "🌙", mine: sleep, days: ["_mia": [1, 2, 3], "_lena": [1, 2]],
                                 status: .passed, settled: true, startDay: today.adding(-4), only: ["_mia", "_lena"])
        var data = AppData(habits: [read, sleep, water, gym], groups: [], results: results)
        data.sharedStreaks = [readTogether, sleepTogether, workFriends, workout]
        data.exceptions = exceptions
        data.savesInitialized = true
        data.photoRulesAccepted = true
        return data
    }

    /// `-fireDemo lit` : tonight "Going to bed" is tapped, so the fire is lit (nothing else is done today).
    /// `-fireDemo dying`: the same, then the phone check says "over": the next open plays the dying fire once, with the reason.
    static func fireDemo(_ m: AppModel) {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-fireDemo"), i + 1 < args.count, let sleep = m.data.habits.first(where: { $0.sleep != nil }) else { return }
        let today = m.todayKey
        let night = NightKey.night(for: m.currentTime, in: m.timeZone)
        m.commit { d in
            d.results.removeAll { $0.memberID == AppData.meID && $0.habitID != sleep.id && $0.day == today }
            d.results.removeAll { $0.memberID == AppData.meID && $0.habitID == sleep.id && $0.day == night }
            d.results.append(DayResult(memberID: AppData.meID, habitID: sleep.id, day: night, status: .done,
                                       updatedAt: m.currentTime.addingTimeInterval(-3600), timeZoneID: m.timeZone.identifier))
        }
        if args[i + 1] == "dying" {
            AppGroupNightStore().markFailed(night.start(in: m.timeZone), habit: sleep.id)
            FireViolations().record(night, at: m.currentTime.addingTimeInterval(-600), habit: sleep.id)
        }
    }

    /// Likes and comments live in the sync's memory, so they are added after the model starts.
    static func addSocial(_ m: AppModel) {
        fireDemo(m)
        guard let s = m.data.sharedStreaks.first, let sync = m.publicSync else { return }
        let yesterday = m.todayKey.adding(-1)
        let myItem = FeedKey.make(s.id, .checkin, user: "_me", stint: 0, day: yesterday, n: 0, unit: .day)
        let miaItem = FeedKey.make(s.id, .checkin, user: "_mia", stint: 0, day: m.todayKey, n: 0, unit: .day)
        let avaItem = FeedKey.make(s.id, .checkin, user: "_ava", stint: 0, day: m.todayKey, n: 0, unit: .day)
        sync.commentCache[s.id] = [
            "_mia": ["d1": FeedComment(item: myItem, text: "Nice streak! 🔥", at: Date().addingTimeInterval(-3 * 3600), itemDay: yesterday)],
            "_kai": ["d2": FeedComment(item: miaItem, text: "Which book is it?", at: Date().addingTimeInterval(-3600), itemDay: m.todayKey)],
            "_lena": ["d3": FeedComment(item: avaItem, text: "Go Ava, 100 tomorrow! 💯", at: Date().addingTimeInterval(-20 * 60), itemDay: m.todayKey)],
        ]
        m.commit { d in
            guard let i = d.sharedStreaks.firstIndex(where: { $0.id == s.id }) else { return }
            d.sharedStreaks[i].reactions["_sam", default: [:]][myItem] = FeedLike(on: true, v: 1, at: Date().addingTimeInterval(-5 * 3600), itemDay: yesterday)
            d.sharedStreaks[i].reactions["_lena", default: [:]][myItem] = FeedLike(on: true, v: 1, at: Date().addingTimeInterval(-4 * 3600), itemDay: yesterday)
            d.sharedStreaks[i].reactions["_kai", default: [:]][miaItem] = FeedLike(on: true, v: 1, at: Date().addingTimeInterval(-1800), itemDay: m.todayKey)
        }
    }
}
extension DemoSeed {
    /// Demo photos for screenshots (Debug only; real photos come sealed from the public database).
    static func photo(_ p: SharedPhoto) -> UIImage? {
        guard p.name.hasPrefix("demo-img"), let back = UIImage(named: p.name == "demo-img-dual" ? "hero-evening" : "hero-day") else { return nil }
        return DualPhotoCompositor.compose(back: back, selfie: p.name == "demo-img-dual" ? UIImage(named: "avatar_04") : nil)
    }
}
#endif
