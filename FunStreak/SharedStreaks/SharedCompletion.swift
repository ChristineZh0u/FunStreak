import Foundation

/// The moment my check-in completes the shared goal for this period (plan §7.5, §15 #21).
struct SharedCompletion: Equatable, Identifiable {
    var id: UUID { streakID }
    var streakID: UUID
    var name: String
    var emoji: String
    /// The shared streak's number including this period ("Week 9 Together").
    var count: Int
    var unit: TodayViewModel.Unit
    /// My own progress before and after ("2/3 -> 3/3").
    var myBefore: Int
    var myAfter: Int
    var target: Int
    /// A new best together: a stronger milestone.
    var newBest: Bool

    /// Fires only when MY check-in flips the current period from not met to met for everyone counted, with at least
    /// two people counted. A friend's completion, an undo, or a period that cannot succeed (waiting, paused) never fires.
    static func detect(streak s: SharedStreak, before: SharedStreakStatus, after: SharedStreakStatus, me: UUID) -> SharedCompletion? {
        guard let b = before.currentPeriod, let a = after.currentPeriod, b.period == a.period else { return nil }
        guard !b.allMet, a.allMet, a.outcome == .open || a.outcome == .succeeded else { return nil }
        guard let myB = b.progress.first(where: { $0.memberID == me }), let myA = a.progress.first(where: { $0.memberID == me }),
              myA.state == .active, myA.done > myB.done else { return nil }
        return SharedCompletion(streakID: s.id, name: s.goal.name, emoji: s.goal.emoji, count: after.current,
                                unit: TodayViewModel.Unit(s.goal.schedule.period), myBefore: myB.done, myAfter: myA.done,
                                target: myA.target, newBest: after.current > before.best)
    }
}
