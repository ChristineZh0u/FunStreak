import Foundation

/// Pure group rules from docs/SHARING_PLAN.md §3.7-3.8: who counts on a day, when a day is final,
/// the flame, the anonymous ledger, shown streaks and result merging.
struct GroupStreakRules {
    /// D1: a member's day is final at their local end of day plus this.
    var finalGrace: TimeInterval = 36 * 3600
    /// D1: this many local days without a heartbeat makes a member inactive.
    var inactiveAfterDays = 3
    /// First weekday (1=Sun ... 7=Sat) for times-per-week week boundaries. The group judges all members by one calendar.
    var firstWeekday = Calendar.current.firstWeekday
    /// Returns true when a member's habit day is excused or kept by a streak save, so that day is "not counted" for
    /// them (like an inactive member) and does not break the group flame. Default: nothing is excused.
    var notCounted: (_ member: UUID, _ habit: UUID, _ day: LocalDay) -> Bool = { _, _, _ in false }

    struct Key: Hashable {
        var memberID: UUID
        var habitID: UUID
        var day: LocalDay
    }

    static func index(_ results: [DayResult]) -> [Key: DayResult] {
        Dictionary(results.map { (Key(memberID: $0.memberID, habitID: $0.habitID, day: $0.day), $0) },
                   uniquingKeysWith: { a, b in ResultMerge.merge(a, b) })
    }

    // MARK: Who counts

    /// Daily: checked in. Sleep: the night settled as passed (a "going to bed" tap alone is not enough).
    private func isDone(_ link: GroupLink, _ day: LocalDay, _ results: [Key: DayResult]) -> Bool {
        guard let r = results[Key(memberID: link.memberID, habitID: link.habitID, day: day)] else { return false }
        return link.isSleep ? (r.settled && r.status == .passed) : r.isSuccess
    }

    /// A link counts from the first full day after linking. On its unlink day it counts only if already done.
    func activeLinks(_ group: FriendGroup, member: UUID, day: LocalDay, results: [Key: DayResult]) -> [GroupLink] {
        group.links(of: member).filter { link in
            guard link.linkedDay < day else { return false }
            guard let off = link.unlinkedDay else { return true }
            return day < off || (day == off && isDone(link, day, results))
        }
    }

    /// Whether an active link is DUE on a day. Day-based: the schedule says so. Times-per-week: due every day until
    /// the week's target is met, then not due for the rest of that week (the member has already done their share).
    func isDue(_ link: GroupLink, _ day: LocalDay, results: [Key: DayResult]) -> Bool {
        if case .timesPerPeriod(let p, let target) = link.schedule {
            // Due every day of the period until the target is met; then the member is not counted the rest of it.
            let start = Schedule.periodStart(p, of: day, firstWeekday: firstWeekday)
            var doneBefore = 0
            var d = start
            while d < day { if isDone(link, d, results) { doneBefore += 1 }; d = d.adding(1) }
            return doneBefore < target
        }
        return link.schedule.isDue(day)
    }

    /// Active links that are due on this day and not excused / saved. An excused or saved day drops the link, so a
    /// member with nothing left due is "not counted" (the flame does not break for them).
    func dueLinks(_ group: FriendGroup, member: UUID, day: LocalDay, results: [Key: DayResult]) -> [GroupLink] {
        activeLinks(group, member: member, day: day, results: results).filter {
            isDue($0, day, results: results) && !notCounted(member, $0.habitID, day)
        }
    }

    /// No heartbeat on any of the 3 local days before `day`, counting only days from the join day on.
    func isInactive(_ m: Membership, day: LocalDay) -> Bool {
        let first = day.adding(-inactiveAfterDays)
        guard first >= m.joinDay else { return false }
        return (1...inactiveAfterDays).allSatisfy { !m.heartbeatDays.contains(day.adding(-$0)) }
    }

    /// Approved, joined before `day`, not left before it (leave day counts only if done), active, and with at least one
    /// DUE habit that day. A day on which the member has nothing due is "not counted" for them (like an excused day).
    func isCounted(_ m: Membership, in group: FriendGroup, day: LocalDay, results: [Key: DayResult]) -> Bool {
        guard m.state == .approved, m.joinDay < day, !isInactive(m, day: day) else { return false }
        guard !activeLinks(group, member: m.memberID, day: day, results: results).isEmpty else { return false }
        let due = dueLinks(group, member: m.memberID, day: day, results: results)
        guard !due.isEmpty else { return false }
        if let left = m.leftDay {
            if day > left { return false }
            if day == left { return due.allSatisfy { isDone($0, day, results) } }
        }
        return true
    }

    // MARK: One member's day

    struct MemberDay: Equatable {
        var counted: Bool
        var final: Bool
        var complete: Bool
    }

    func memberDay(_ m: Membership, in group: FriendGroup, day: LocalDay,
                   results: [Key: DayResult], now: Date) -> MemberDay {
        guard isCounted(m, in: group, day: day, results: results) else { return MemberDay(counted: false, final: true, complete: false) }
        let links = dueLinks(group, member: m.memberID, day: day, results: results)
        let end = day.end(in: m.timeZone)
        let timedOut = now >= end.addingTimeInterval(finalGrace)
        let settled = links.allSatisfy { link in
            guard let r = results[Key(memberID: m.memberID, habitID: link.habitID, day: day)] else { return false }
            if link.isSleep { return r.settled }
            return r.settled || (r.isSuccess && now >= end)
        }
        let complete = links.allSatisfy { isDone($0, day, results) }
        return MemberDay(counted: true, final: settled || timedOut, complete: complete)
    }

    // MARK: Group day and flame

    enum GroupDay: Equatable {
        case pause                     // nobody counted
        case waiting([UUID])           // not final; these members are not settled yet
        case final(counted: Int, complete: Bool)
    }

    func groupDay(_ group: FriendGroup, day: LocalDay, results: [Key: DayResult], now: Date) -> GroupDay {
        let days = group.members.map { ($0.memberID, memberDay($0, in: group, day: day, results: results, now: now)) }
        let counted = days.filter { $0.1.counted }
        if counted.isEmpty { return .pause }
        let waiting = counted.filter { !$0.1.final }.map(\.0)
        if !waiting.isEmpty { return .waiting(waiting) }
        return .final(counted: counted.count, complete: counted.allSatisfy { $0.1.complete })
    }

    /// Appends every newly final day to the ledger, in order, stopping at the first day that is not final.
    /// Existing entries are never changed (write-once).
    func extendLedger(_ group: FriendGroup, results: [Key: DayResult], now: Date, today: LocalDay) -> [FlameDay] {
        var ledger = group.ledger.sorted { $0.day < $1.day }
        var day = ledger.last.map { $0.day.adding(1) } ?? group.createdDay
        while day <= today {
            switch groupDay(group, day: day, results: results, now: now) {
            case .pause: ledger.append(FlameDay(day: day, countedMembers: 0, complete: false))
            case .final(let counted, let complete): ledger.append(FlameDay(day: day, countedMembers: counted, complete: complete))
            case .waiting: return ledger
            }
            day = day.adding(1)
        }
        return ledger
    }

    /// The flame from the ledger: a pause changes nothing, a complete day adds 1, any other final day resets to 0.
    static func flame(_ ledger: [FlameDay]) -> Int {
        ledger.sorted { $0.day < $1.day }.reduce(0) { flame, d in
            d.countedMembers == 0 ? flame : (d.complete ? flame + 1 : 0)
        }
    }

    struct FlameStatus: Equatable {
        var flame: Int
        /// The first day that is not final yet, and who it waits for.
        var waitingDay: LocalDay?
        var waitingOn: [UUID]
    }

    func flameStatus(_ group: FriendGroup, results: [Key: DayResult], now: Date, today: LocalDay) -> FlameStatus {
        let ledger = extendLedger(group, results: results, now: now, today: today)
        let next = ledger.last.map { $0.day.adding(1) } ?? group.createdDay
        var waiting: [UUID] = []
        if next <= today, case .waiting(let who) = groupDay(group, day: next, results: results, now: now) { waiting = who }
        return FlameStatus(flame: Self.flame(ledger), waitingDay: waiting.isEmpty ? nil : next, waitingOn: waiting)
    }

    // MARK: Shown streak

    /// The streak a group sees for one link. With `showHistory` off, only days from the join day on count.
    /// The habit's own streak is never changed. Only due days count; a times-per-period habit counts in that period.
    static func shownStreak(successDays: Set<LocalDay>, today: LocalDay, joinDay: LocalDay, showHistory: Bool,
                            schedule: Schedule = .daily, firstWeekday: Int = Calendar.current.firstWeekday,
                            skipped: Set<LocalDay> = []) -> Int {
        let days = showHistory ? successDays : successDays.filter { $0 >= joinDay }
        if case .timesPerPeriod(let p, let target) = schedule {
            return ScheduleStreak.periods(p, target: target, success: days, today: today, firstWeekday: firstWeekday,
                                          firstDay: days.min())
        }
        return ScheduleStreak.dayBased(schedule, success: days, today: today, firstDay: days.min(), skipped: skipped)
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
