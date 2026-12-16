import Foundation

/// A member's place in one period (plan §5.1, §15 #3, #7).
enum MemberPeriodState: Equatable {
    case joining          // joined before or during this period but required only from a later one ("Joining")
    case active           // required this period
    case excused          // a planned break or a streak save covers the whole period: not required, not failed
    case inactive         // quiet (day: 3 days with no heartbeat; longer periods: the whole period): not required
    case left             // left in or before this period
    case notMember        // joined after this period
}

/// One member's progress in one period.
struct SharedStreakProgress: Equatable {
    var memberID: UUID
    var userID: String?
    var name: String
    /// Check-ins that count, clamped to the target for display (§15 #20).
    var done: Int
    /// The target after excused days (target minus excused days, at least 1).
    var target: Int
    var state: MemberPeriodState
    var met: Bool
    /// This member's part of the period can no longer change.
    var settled: Bool
}

/// How a period stands.
enum PeriodOutcome: Equatable {
    case waiting          // fewer than 2 people take part: neither a success nor a break
    case paused           // fewer than 2 counted people (the rest excused or quiet): neither
    case open             // not final yet
    case succeeded
    case broken
}

struct PeriodEvaluation: Equatable {
    var period: SharedStreakPeriod
    var outcome: PeriodOutcome
    var isFinal: Bool
    /// Every counted member has met the target (a provisional success while `outcome == .open`).
    var allMet: Bool
    /// One row per member who belongs to the period or is joining, in join order.
    var progress: [SharedStreakProgress]
}

enum SharedStreakState: Equatable {
    case waiting(needed: Int)     // fewer than 2 people can take part in the current period
    case active
    case paused
    case broken(lost: Int)        // the last finished period broke a run of `lost`; clears once the new period starts
    case ended
    case unsupported              // a newer phone wrote something this build cannot judge
}

struct SharedStreakStatus: Equatable {
    var state: SharedStreakState
    /// Finished successes in a row, plus a provisional +1 for each later period that is already met.
    var current: Int
    var best: Int
    var currentPeriod: PeriodEvaluation?
    /// Members still needed for the oldest unfinished period.
    var waitingOn: [UUID]
}

/// Pure shared-streak rules. Reads results; never writes anything personal (§3.2, D-S7).
struct SharedStreakRules {
    var finalGrace: TimeInterval = ResultIndex.finalGrace
    var inactiveAfterDays = ResultIndex.inactiveAfterDays
    /// A period needs at least this many counted people to succeed; with fewer it is paused (§15 #8).
    static let minCounted = 2
    /// The largest time-zone spread used for finality (§15 #18).
    static let maxZoneSpread: TimeInterval = 14 * 3600
    /// An approved planned break covers this member's day.
    var onBreak: (_ member: UUID, _ habit: UUID, _ day: LocalDay) -> Bool = { _, _, _ in false }
    /// A streak save covers this member's day.
    var saved: (_ member: UUID, _ habit: UUID, _ day: LocalDay) -> Bool = { _, _, _ in false }
    /// The member's linked habit is gone (deleted, or never published): they cannot take part until they relink.
    var isUnlinked: (_ member: SharedStreakMember) -> Bool = { _ in false }
    /// The zone used when a member's own time zone is unknown: the app's, not the device's.
    var fallbackZone: TimeZone = .current

    typealias Results = [ResultIndex.Key: DayResult]

    // MARK: One member, one period

    private func days(_ p: SharedStreakPeriod) -> [LocalDay] { (0...p.start.days(to: p.end)).map { p.start.adding($0) } }

    private func isExcused(_ m: SharedStreakMember, _ day: LocalDay) -> Bool {
        onBreak(m.memberID, m.habitID, day) || saved(m.memberID, m.habitID, day)
    }

    private func zone(_ m: SharedStreakMember) -> TimeZone { TimeZone(identifier: m.timeZoneID) ?? fallbackZone }

    /// When this member's part of the period times out: its end in their zone plus the grace.
    private func deadline(_ m: SharedStreakMember, _ p: SharedStreakPeriod) -> Date {
        p.end.end(in: zone(m)).addingTimeInterval(finalGrace)
    }

    private func doneCount(_ m: SharedStreakMember, _ p: SharedStreakPeriod, _ results: Results) -> Int {
        days(p).filter { results[ResultIndex.Key(memberID: m.memberID, habitID: m.habitID, day: $0)]?.isSuccess == true }.count
    }

    private func isQuiet(_ m: SharedStreakMember, _ p: SharedStreakPeriod, _ results: Results, now: Date) -> Bool {
        if p.start == p.end {
            // A day: no heartbeat on the 3 days before it, counted from the join day on (as the old group rule).
            // A check-in is a sign of life too, even without a heartbeat record.
            let first = p.start.adding(-inactiveAfterDays)
            guard first >= m.joinDay else { return false }
            return (1...inactiveAfterDays).allSatisfy { back in
                let day = p.start.adding(-back)
                return !m.heartbeatDays.contains(day)
                    && results[ResultIndex.Key(memberID: m.memberID, habitID: m.habitID, day: day)]?.isSuccess != true
            }
        }
        // Longer periods: only once the period is over, and only if there was no sign of life in the whole period.
        guard now >= deadline(m, p) else { return false }
        let periodDays = Set(days(p))
        return m.heartbeatDays.isDisjoint(with: periodDays) && doneCount(m, p, results) == 0
    }

    func state(_ m: SharedStreakMember, in s: SharedStreak, period p: SharedStreakPeriod, results: Results, now: Date) -> MemberPeriodState {
        let majority = s.goal.rule(at: p.start) == .majority
        // Majority (D4): the set is frozen at the period start, so a leaver stays in the period they leave.
        if let left = m.leftDay, majority ? left < p.start : left <= p.end { return .left }
        let activeFrom = majority ? SharedStreakPeriods.activeFromNextPeriod(m, goal: s.goal) : SharedStreakPeriods.activeFrom(m, goal: s.goal)
        if activeFrom > p.start { return m.joinDay <= p.end ? .joining : .notMember }
        if isUnlinked(m) { return .inactive }
        if days(p).allSatisfy({ isExcused(m, $0) }) { return .excused }
        // Majority (D5): a quiet member is never left out; not checking in is a miss.
        if !majority, isQuiet(m, p, results, now: now) { return .inactive }
        return .active
    }

    /// The member's own target for period `p` (D2, D7, N5). Before the majority rule, or for an older build that
    /// publishes none, the goal's target. A change dated inside `p` applies to `p` only while the target in force was
    /// not met yet by the end of the change's day; otherwise it waits for the next period (nobody un-meets or rescues a
    /// period after the fact). A finished period is never judged again (the ledger), so no change reaches it.
    func memberTarget(_ m: SharedStreakMember, in s: SharedStreak, period p: SharedStreakPeriod, results: Results) -> Int {
        let goalTarget = s.goal.target(at: p.start)
        guard s.goal.rule(at: p.start) == .majority, let list = m.targets, !list.isEmpty else { return goalTarget }
        let maxT = MemberTargets.maxTarget(s.goal.schedule)
        var t = list.last(where: { $0.from <= p.start })?.target ?? list[0].target
        for c in list where c.from > p.start && c.from <= p.end {
            let doneByThen = days(p).filter { $0 <= c.from && results[ResultIndex.Key(memberID: m.memberID, habitID: m.habitID, day: $0)]?.isSuccess == true }.count
            if doneByThen >= min(max(t, 1), maxT) { break }
            t = c.target
        }
        return min(max(t, 1), maxT)
    }

    func progress(_ m: SharedStreakMember, in s: SharedStreak, period p: SharedStreakPeriod, results: Results, now: Date) -> SharedStreakProgress {
        let st = state(m, in: s, period: p, results: results, now: now)
        let excusedDays = days(p).filter { isExcused(m, $0) }.count
        let target = max(1, memberTarget(m, in: s, period: p, results: results) - (p.start == p.end ? 0 : excusedDays))
        let raw = doneCount(m, p, results)
        let met = raw >= target
        // A period's success settles only once it is over (an undo inside it is honored, §15 #5); a miss only at the
        // deadline.
        let settled = now >= deadline(m, p) || (met && now >= p.end.end(in: zone(m)))
        return SharedStreakProgress(memberID: m.memberID, userID: m.userID, name: m.name, done: min(raw, target), target: target,
                                    state: st, met: met, settled: settled)
    }

    // MARK: One period

    func evaluate(_ s: SharedStreak, period p: SharedStreakPeriod, results: Results, now: Date) -> PeriodEvaluation {
        let rows = s.members.map { progress($0, in: s, period: p, results: results, now: now) }
        let shown = rows.filter { $0.state != .notMember && $0.state != .left }
        let belonging = rows.filter { [.active, .excused, .inactive].contains($0.state) }
        let counted = rows.filter { $0.state == .active }
        // Final once every member's deadline passed (spread clamped), or every counted member is settled.
        let deadlines = s.members.filter { m in belonging.contains { $0.memberID == m.memberID } }.map { deadline($0, p) }
        let timedOut: Bool = {
            guard let earliest = deadlines.min(), let latest = deadlines.max() else {
                return now >= p.end.end(in: .current).addingTimeInterval(finalGrace)
            }
            return now >= min(latest, earliest.addingTimeInterval(SharedStreakRules.maxZoneSpread))
        }()
        let allSettled = !counted.isEmpty && counted.allSatisfy(\.settled)
        let isFinal = timedOut || allSettled
        let allMet = !counted.isEmpty && Self.isMet(rule: s.goal.rule(at: p.start), counted: counted)
        let outcome: PeriodOutcome
        if belonging.count < SharedStreakRules.minCounted { outcome = .waiting }
        else if counted.count < SharedStreakRules.minCounted { outcome = .paused }
        else if !isFinal { outcome = .open }
        else { outcome = allMet ? .succeeded : .broken }
        return PeriodEvaluation(period: p, outcome: outcome, isFinal: isFinal, allMet: allMet, progress: shown)
    }

    /// The one place a rule is applied (§3.5). Later rules ("at least N", "group total") are new cases here; progress
    /// already carries `done` and `target`.
    static func isMet(rule: SharedStreakRule, counted: [SharedStreakProgress]) -> Bool {
        switch rule {
        case .allActive: return counted.allSatisfy(\.met)
        case .majority: return counted.filter(\.met).count >= SharedStreakRule.minimumRequired(counted.count)
        }
    }

    /// "3 of 4 done, needs 3" for a period: met people, the set, and how many must meet (nil while fewer than 2).
    static func tally(_ e: PeriodEvaluation, rule: SharedStreakRule) -> (done: Int, of: Int, needed: Int?) {
        let counted = e.progress.filter { $0.state == .active }
        let needed: Int? = counted.count < minCounted ? nil
            : (rule == .majority ? SharedStreakRule.minimumRequired(counted.count) : counted.count)
        return (counted.filter(\.met).count, counted.count, needed)
    }

    /// Delete is offered only when nobody else is in (left members do not count).
    static func canDelete(_ s: SharedStreak, me: UUID) -> Bool {
        s.members.filter { $0.leftDay == nil }.allSatisfy { $0.memberID == me }
    }

    // MARK: Ledger (runs) and fold

    /// The ledger this phone uses: the owner's published runs are the authority for every period they cover; local
    /// runs only fill in the periods after them (§15 #2).
    func effectiveLedger(_ s: SharedStreak) -> [SharedPeriodRun] {
        guard let owner = s.ownerLedger, let ownerLast = owner.last?.last else { return s.ledger }
        var runs = owner
        for r in s.ledger where r.last > ownerLast {
            // Keep only the part of a local run that lies after the owner's last period.
            var start = r.first
            var skipped = 0
            while start <= ownerLast, skipped < r.count {
                guard let real = SharedStreakPeriods.period(containing: start, goal: s.goal) else { break }
                start = SharedStreakPeriods.next(after: real, goal: s.goal).start
                skipped += 1
            }
            guard skipped < r.count else { continue }
            if let i = runs.indices.last, runs[i].outcome == r.outcome {
                runs[i].last = r.last
                runs[i].count += r.count - skipped
            } else {
                runs.append(SharedPeriodRun(first: start, last: r.last, count: r.count - skipped, outcome: r.outcome))
            }
        }
        return runs
    }

    /// The first period the streak judges: the creator's first period.
    func firstPeriod(_ s: SharedStreak) -> SharedStreakPeriod {
        SharedStreakPeriods.firstPeriod(startingOnOrAfter: s.goal.startDay, goal: s.goal)
    }

    /// Appends every finished period after the last one in `ledger`, up to the first unfinished one. Runs of the same
    /// outcome merge (§15 #12). Periods after the end day are not judged.
    func extendLedger(_ s: SharedStreak, results: Results, now: Date, today: LocalDay) -> [SharedPeriodRun] {
        var runs = effectiveLedger(s)
        var p = period(after: runs, s)
        while p.start <= today, s.endedDay.map({ p.start <= $0 }) ?? true {
            let e = evaluate(s, period: p, results: results, now: now)
            guard e.isFinal else { break }
            let outcome: SharedPeriodOutcome = switch e.outcome {
            case .succeeded: .succeeded
            case .broken: .broken
            case .paused: .paused
            case .waiting, .open: .waiting
            }
            Self.append(&runs, period: p.start, outcome)
            p = SharedStreakPeriods.next(after: p, goal: s.goal)
        }
        return runs
    }

    /// The first period not yet in `runs`.
    func period(after runs: [SharedPeriodRun], _ s: SharedStreak) -> SharedStreakPeriod {
        guard let last = runs.last, let real = SharedStreakPeriods.period(containing: last.last, goal: s.goal) else { return firstPeriod(s) }
        return SharedStreakPeriods.next(after: real, goal: s.goal)
    }

    static func append(_ runs: inout [SharedPeriodRun], period start: LocalDay, _ outcome: SharedPeriodOutcome) {
        if let i = runs.indices.last, runs[i].outcome == outcome {
            runs[i].last = start
            runs[i].count += 1
        } else {
            runs.append(SharedPeriodRun(first: start, last: start, count: 1, outcome: outcome))
        }
    }

    /// Successes in a row (paused and waiting neither add nor break), the best run, and the run a break ended.
    static func fold(_ runs: [SharedPeriodRun]) -> (current: Int, best: Int, lostByLastBreak: Int?) {
        var current = 0, best = 0
        var lost: Int?
        for r in runs {
            switch r.outcome {
            case .succeeded:
                current += r.count
                best = max(best, current)
                lost = nil
            case .broken:
                if current > 0 { lost = current }          // a second break in a row keeps the note about the lost run
                current = 0
            case .paused, .waiting:
                continue
            }
        }
        return (current, best, lost)
    }

    // MARK: Status

    func status(_ s: SharedStreak, results: Results, now: Date, today: LocalDay) -> SharedStreakStatus {
        let runs = extendLedger(s, results: results, now: now, today: today)
        let (finished, bestFinished, lost) = Self.fold(runs)
        if s.unsupported || !s.goal.isRuleKnown { return SharedStreakStatus(state: .unsupported, current: finished, best: bestFinished, currentPeriod: nil, waitingOn: []) }

        // Unfinished periods since the ledger: a met one adds a provisional +1 (it can still be undone).
        var provisional = 0
        var earlierOpenMet = true
        var waitingOn: [UUID] = []
        var latest: PeriodEvaluation?
        var p: SharedStreakPeriod? = period(after: runs, s)
        while let cur = p, cur.start <= today {
            let e = evaluate(s, period: cur, results: results, now: now)
            if waitingOn.isEmpty, e.outcome == .open {
                waitingOn = e.progress.filter { $0.state == .active && !$0.met }.map(\.memberID)
            }
            // A provisional +1 only while every earlier unfinished period is met too.
            if e.outcome == .open {
                if e.allMet && earlierOpenMet { provisional += 1 } else { earlierOpenMet = false }
            }
            latest = e
            p = SharedStreakPeriods.next(after: cur, goal: s.goal)
        }
        let current = finished + provisional
        let best = max(bestFinished, current)
        // Before the first period, show the coming one, so the people are listed.
        let shownPeriod: PeriodEvaluation? = latest ?? evaluate(s, period: SharedStreakPeriods.period(containing: today, goal: s.goal)
                                                 ?? SharedStreakPeriods.firstPeriod(startingOnOrAfter: today, goal: s.goal),
                                             results: results, now: now)

        let state: SharedStreakState
        if s.endedDay != nil { state = .ended }
        else if let e = shownPeriod, e.outcome == .waiting {
            let belonging = e.progress.filter { [.active, .excused, .inactive].contains($0.state) }.count
            let joining = e.progress.filter { $0.state == .joining }.count
            // Majority (D10): someone who joined counts from the next period; until then the group is paused, not waiting.
            if s.goal.rule(at: e.period.start) == .majority, belonging + joining >= SharedStreakRules.minCounted { state = .paused }
            else { state = .waiting(needed: max(1, SharedStreakRules.minCounted - belonging)) }
        } else if let e = shownPeriod, e.outcome == .paused { state = .paused }
        else if let lost, lost > 0, runs.last?.outcome == .broken,
                shownPeriod.map({ $0.progress.allSatisfy { $0.done == 0 } }) ?? true {
            state = .broken(lost: lost)
        } else { state = .active }
        return SharedStreakStatus(state: state, current: current, best: best, currentPeriod: shownPeriod, waitingOn: waitingOn)
    }
}
