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
