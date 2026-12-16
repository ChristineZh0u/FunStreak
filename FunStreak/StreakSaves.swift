import Foundation

/// Pure rules for streak saves (the "ice flame" pool). A saved day keeps a streak alive without adding to it, exactly
/// like an excused day; it is fed to the streak maths as a skipped day. The pool is one per user, capped at 3, and a
/// save is earned each time any habit's current streak reaches a new multiple of 7 in its own unit (7, 14, 21, ...).
enum StreakSaves {
    static let cap = 3
    static let milestoneStep = 7

    /// The multiples of 7 that a current streak of `streak` has reached (7, 14, ... <= streak).
    static func milestones(upTo streak: Int) -> Set<Int> {
        guard streak >= milestoneStep else { return [] }
        return Set(stride(from: milestoneStep, through: streak, by: milestoneStep))
    }

    /// Which milestones are newly earned when moving from `before` to `after` milestone sets.
    static func newlyEarned(before: [Int], after: [Int]) -> [Int] {
        Array(Set(after).subtracting(before)).sorted()
    }

    /// The balance after earning `count` saves: never above the cap.
    static func grant(balance: Int, count: Int) -> Int { min(cap, max(0, balance) + max(0, count)) }

    /// The balance after an undo takes `count` saves back: never below 0 (a save already spent is not clawed back).
    static func takeBack(balance: Int, count: Int) -> Int { max(0, balance - max(0, count)) }

    /// One step of the earn ledger for a habit. `isUndo` is true when the user un-checked a day.
    /// - A new run (different start) resets the habit's milestones, so a rebuilt streak can earn again.
    /// - A lost streak (no run, `runStart == nil`) changes nothing: the save stays ready for the missed-day sheet.
    /// - Growing earns each new multiple of 7 once; an undo below a milestone takes that save back.
    struct LedgerStep: Equatable {
        var milestones: [Int]
        var runStart: LocalDay?
        var balance: Int
        var earned: Int          // saves granted in this step (for the quiet toast)
    }

    static func step(milestones: [Int], runStart: LocalDay?, balance: Int,
                     streak: Int, currentRunStart: LocalDay?, isUndo: Bool) -> LedgerStep {
        guard let start = currentRunStart else {
            return LedgerStep(milestones: milestones, runStart: runStart, balance: balance, earned: 0)
        }
        var had = Set(start == runStart ? milestones : [])
        let reached = self.milestones(upTo: streak)
        var bal = balance, earned = 0
        if isUndo {
            let removed = had.subtracting(reached)
            bal = takeBack(balance: bal, count: removed.count)
            had.subtract(removed)
        } else {
            let new = reached.subtracting(had)
            let after = grant(balance: bal, count: new.count)
            earned = after - bal
            bal = after
            had.formUnion(new)
        }
        return LedgerStep(milestones: had.sorted(), runStart: start, balance: bal, earned: earned)
    }

    // MARK: Spending on a missed gap

    /// Whether a run of missed due days can be fully covered by the available saves. All-or-nothing: a partial gap is
    /// refused (the streak is lost and no saves are spent).
    struct SpendPlan: Equatable {
        var days: [LocalDay]     // the missed due days to cover, oldest first
        var cost: Int { days.count }
    }

    /// Plans spending `available` saves over the missed due days (oldest first). Returns nil when there are not enough
    /// saves to cover the whole gap.
    static func plan(missedDueDays: [LocalDay], available: Int) -> SpendPlan? {
        let days = missedDueDays.sorted()
        guard !days.isEmpty, available >= days.count else { return nil }
        return SpendPlan(days: days)
    }
}
