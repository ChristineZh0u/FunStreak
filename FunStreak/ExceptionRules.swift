import Foundation

/// Pure rules for streak exceptions (vacation / emergency / sick / planned break). An excused day neither breaks the
/// streak nor adds to it: it is passed to `DayStreak` as a "skipped" day, exactly like a date-line gap.
enum ExceptionRules {
    static let maxExcusedPer90Days = 14
    static let maxBreakLength = 14          // a planned break is at most 14 days
    static let maxBreakLeadDays = 60        // and can't start more than 60 days ahead

    /// All days covered by approved exceptions for a habit, within the given set of exceptions.
    static func excusedDays(_ exceptions: [StreakException], habit: UUID) -> Set<LocalDay> {
        var days = Set<LocalDay>()
        for e in exceptions where e.habitID == habit && e.state == .approved {
            var d = e.startDay
            while d <= e.endDay { days.insert(d); d = d.adding(1) }
        }
        return days
    }

    /// How many excused days this habit uses in the rolling 90-day cap window: the 90 days ending `today`, plus
    /// any days already set aside ahead (a planned break counts against the cap too, not only past days).
    static func usedInWindow(_ exceptions: [StreakException], habit: UUID, today: LocalDay) -> Int {
        let from = today.adding(-90)
        return excusedDays(exceptions, habit: habit).filter { $0 > from }.count
    }

    /// Whether a personal habit may add `count` more excused days without passing the rolling cap.
    static func withinCap(_ exceptions: [StreakException], habit: UUID, today: LocalDay, adding count: Int = 1) -> Bool {
        usedInWindow(exceptions, habit: habit, today: today) + count <= maxExcusedPer90Days
    }

    // MARK: Allowance summary (shown on Plan a break and Request an exception)

    struct Allowance: Equatable {
        var used: Int               // excused days counted in the rolling window (recent past and planned ahead)
        var left: Int               // 14 - used, never below 0
        var nextRefill: LocalDay?   // when the soonest counted day drops out of the window (that day + 90)
        var refillCount: Int        // how many days come back on `nextRefill`
    }

    /// The numbers for the allowance summary. A counted day comes back 90 days after it (it then falls out of the
    /// window). With nothing used, `nextRefill` is nil.
    static func allowance(_ exceptions: [StreakException], habit: UUID, today: LocalDay) -> Allowance {
        let from = today.adding(-90)
        let counted = excusedDays(exceptions, habit: habit).filter { $0 > from }
        let used = counted.count
        guard let oldest = counted.min() else {
            return Allowance(used: 0, left: maxExcusedPer90Days, nextRefill: nil, refillCount: 0)
        }
        let refill = oldest.adding(90)
        return Allowance(used: used, left: max(0, maxExcusedPer90Days - used), nextRefill: refill,
                         refillCount: counted.filter { $0.adding(90) == refill }.count)
    }

    enum PlannedBreakError: Error, Equatable { case tooLong, tooFarAhead, backwards, inThePast, overCap, overlap }

    /// Whether [start, end] overlaps another live (not declined) exception of the habit, ignoring `excluding`.
    static func overlaps(_ exceptions: [StreakException], habit: UUID, start: LocalDay, end: LocalDay,
                         excluding: UUID? = nil) -> Bool {
        exceptions.contains { e in
            e.habitID == habit && e.id != excluding && e.state != .declined && e.startDay <= end && start <= e.endDay
        }
    }

    /// Validates a planned break for a personal habit. A group habit's limits are the same, but approval is separate.
    static func validateBreak(start: LocalDay, end: LocalDay, today: LocalDay,
                              exceptions: [StreakException], habit: UUID) -> PlannedBreakError? {
        guard end >= start else { return .backwards }
        guard start >= today else { return .inThePast }                    // a break starts today or later
        guard today.days(to: start) <= maxBreakLeadDays else { return .tooFarAhead }
        let length = start.days(to: end) + 1
        guard length <= maxBreakLength else { return .tooLong }
        if overlaps(exceptions, habit: habit, start: start, end: end) { return .overlap }
        if !withinCap(exceptions, habit: habit, today: today, adding: length) { return .overCap }
        return nil
    }

    // MARK: Editing and cancelling a break

    enum BreakEditError: Error, Equatable {
        case pastDaysLocked      // tried to move or free days before today
        case backwards, tooLong, tooFarAhead, overCap, overlap
        case finalInGroup        // a changed day is already final in a group (36 h)
        case alreadyOver         // the break ended before today: nothing left to change
    }

    /// The result of an edit or cancel: the new range (nil when the whole break is gone) and which days changed.
    struct BreakChange: Equatable {
        var start: LocalDay?
        var end: LocalDay?
        var added: Set<LocalDay>     // new days (a group must approve these again)
        var removed: Set<LocalDay>   // freed days (withdrawn at once, back to the allowance)
    }

    private static func days(_ start: LocalDay, _ end: LocalDay) -> Set<LocalDay> {
        guard start <= end else { return [] }
        return Set((0...start.days(to: end)).map { start.adding($0) })
    }

    /// Edit a break to [newStart, newEnd]. Days before today are locked: a break that already started keeps its start
    /// and its past days, and its end can't move before today. Same limits as creating, no overlap, within the
    /// allowance (the break's own days don't count against itself), and no changed day may be final in a group.
    static func editBreak(_ e: StreakException, newStart: LocalDay, newEnd: LocalDay, today: LocalDay,
                          exceptions: [StreakException], lockedDays: Set<LocalDay> = []) -> Result<BreakChange, BreakEditError> {
        guard e.endDay >= today else { return .failure(.alreadyOver) }
        guard newEnd >= newStart else { return .failure(.backwards) }
        if e.startDay < today {
            guard newStart == e.startDay, newEnd >= today else { return .failure(.pastDaysLocked) }
        } else {
            guard newStart >= today else { return .failure(.pastDaysLocked) }
            guard today.days(to: newStart) <= maxBreakLeadDays else { return .failure(.tooFarAhead) }
        }
        guard newStart.days(to: newEnd) + 1 <= maxBreakLength else { return .failure(.tooLong) }
        if overlaps(exceptions, habit: e.habitID, start: newStart, end: newEnd, excluding: e.id) { return .failure(.overlap) }
        let old = days(e.startDay, e.endDay), new = days(newStart, newEnd)
        let added = new.subtracting(old), removed = old.subtracting(new)
        if !added.union(removed).isDisjoint(with: lockedDays) { return .failure(.finalInGroup) }
        // The allowance with this break's days replaced by the new ones.
        var others = exceptions.filter { $0.id != e.id }
        var edited = e; edited.startDay = newStart; edited.endDay = newEnd; edited.state = .approved
        others.append(edited)
        if usedInWindow(others, habit: e.habitID, today: today) > maxExcusedPer90Days { return .failure(.overCap) }
        return .success(BreakChange(start: newStart, end: newEnd, added: added, removed: removed))
    }

    /// Cancel a break. A future break goes away whole. A break that already started ends yesterday: today and later
    /// are freed; the past days stay (they keep counting until their 90-day refill).
    static func cancelBreak(_ e: StreakException, today: LocalDay, lockedDays: Set<LocalDay> = []) -> Result<BreakChange, BreakEditError> {
        guard e.endDay >= today else { return .failure(.alreadyOver) }
        let freedFrom = max(e.startDay, today)
        let removed = days(freedFrom, e.endDay)
        if !removed.isDisjoint(with: lockedDays) { return .failure(.finalInGroup) }
        if e.startDay >= today { return .success(BreakChange(start: nil, end: nil, added: [], removed: removed)) }
        return .success(BreakChange(start: e.startDay, end: today.adding(-1), added: [], removed: removed))
    }

    /// Whether a single day may be excused by a request now: yesterday, or a future day within the lead limit, and not a
    /// day that is already too old to touch.
    static func canRequestDay(_ day: LocalDay, today: LocalDay) -> Bool {
        day == today.adding(-1) || (day >= today && today.days(to: day) <= maxBreakLeadDays)
    }
}
