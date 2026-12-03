import Foundation

/// Neutral result lookup and the shared timing constants, used by the people-group rules today and by the shared-streak
/// rules next (docs/SHARED_STREAKS_PLAN.md §15, finding 1). Pure, no SwiftUI.
enum ResultIndex {
    /// A day is final at the member's local end of day (or period end) plus this.
    static let finalGrace: TimeInterval = 36 * 3600
    /// This many local days without a heartbeat makes a member inactive (day periods).
    static let inactiveAfterDays = 3

    struct Key: Hashable {
        var memberID: UUID
        var habitID: UUID
        var day: LocalDay
    }

    /// One result per (member, habit, day); duplicates combine with `ResultMerge.merge`.
    static func index(_ results: [DayResult]) -> [Key: DayResult] {
        Dictionary(results.map { (Key(memberID: $0.memberID, habitID: $0.habitID, day: $0.day), $0) },
                   uniquingKeysWith: { a, b in ResultMerge.merge(a, b) })
    }
}

/// How two copies of the same result combine (plan §3.7, review 11-12).
enum ResultMerge {
    /// Before settling, the latest write wins (an un-check can win). Once either copy is settled, a fail always wins,
    /// then a settled copy beats an unsettled one.
    static func merge(_ a: DayResult, _ b: DayResult) -> DayResult {
        if a.settled || b.settled {
            if a.settled && a.status == .failed { return a }
            if b.settled && b.status == .failed { return b }
            if a.settled != b.settled { return a.settled ? a : b }
        }
        return a.updatedAt >= b.updatedAt ? a : b
    }

    /// What a reader keeps when a new copy arrives. Once the owner's day is final, the stored copy never changes.
    static func accept(incoming: DayResult, existing: DayResult?, dayIsFinal: Bool) -> DayResult {
        guard let existing else { return incoming }
        if dayIsFinal { return existing }
        return merge(existing, incoming)
    }
}
