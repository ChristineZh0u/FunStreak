import Foundation

/// The read surface the Today screen needs. `AppModel` conforms; tests inject a fake. The view model never computes
/// streaks itself — it asks the model, which owns StreakCalculator / GroupStreakRules.
extension TodayModeling {
    func limitToday(habit: Habit.ID) -> ScreenLimitVerdict? { nil }
}

protocol TodayModeling {
    var todayHabits: [Habit] { get }

    func current(habit: Habit.ID) -> Int
    func best(habit: Habit.ID) -> Int
    func isCompletedToday(habit: Habit.ID) -> Bool
    func isDueToday(habit: Habit.ID) -> Bool
    /// True once the habit has any check-in (used for "active" in the hero choice).
    func isActive(habit: Habit.ID) -> Bool
    func streakPeriod(habit: Habit.ID) -> Period?
    /// For a times-per-period habit: how many of the target are done this period, and the target + period.
    func periodProgress(habit: Habit.ID) -> (done: Int, target: Int, period: Period)?
    /// The sleep outcome for a sleep habit tonight/last night, else nil for a non-sleep habit.
    func sleepOutcome(habit: Habit.ID) -> SleepOutcome?
    /// Today's verdict for a Screen Time limit habit, else nil.
    func limitToday(habit: Habit.ID) -> ScreenLimitVerdict?
    /// A one-word exception tag for today ("excused" / "pending"), else nil.
    func exceptionTag(habit: Habit.ID) -> TodayViewModel.ExceptionTag?

    /// Whether the signed-in user already did everything due today (for member dots / "you" state).
    func myMemberID() -> UUID
    /// How the last finished sleep night went, for the card (nil: nothing to say).
    func sleepResult(habit: Habit.ID) -> SleepNightResult?
    /// A phone-check violation whose dying fire has not been shown yet ("habit|day"), and marking it shown.
    func pendingFireDeath() -> String?
    func markFireShown(_ token: String)

    /// Streak saves available to spend right now (earned, capped, minus spent).
    var savesAvailable: Int { get }

    /// The local clock the presenter reads (named to avoid clashing with AppModel's private `now` closure).
    var todayNow: Date { get }
    var todayCalendar: Calendar { get }
    /// The hour the app's day starts (0 or 4, docs/DAY_START_PLAN.md).
    var todayStartHour: Int { get }
    /// The name the person typed for the greeting, or nil when they have not chosen one.
    var todayDisplayName: String? { get }

    /// Shared streaks, and their numbers from `SharedStreakRules` (the presenter never judges a period itself).
    var todaySharedStreaks: [SharedStreak] { get }
    func sharedStatus(_ s: SharedStreak) -> SharedStreakStatus
    /// Each person's own current streak by member ID (for the mark after their name).
    func memberStreaks(_ s: SharedStreak) -> [UUID: Int]
    /// Who has checked in but whose number counts later ("sleep": after waking), by member ID.
    func memberPending(_ s: SharedStreak) -> [UUID: String]
}

/// Pure presenter for the Today screen. Produces plain value types the views render without any streak maths.
struct TodayViewModel {
    let model: TodayModeling
    /// Today's switch (docs/GROUPS_VS_PERSONAL_DESIGN.md, Option 3). Nil: every habit (older callers and tests).
    var mode: Mode? = nil

    init(_ model: TodayModeling, mode: Mode? = nil) { self.model = model; self.mode = mode }

    /// Personal = my own habits in no group; Groups = habits linked to a group streak I am in.
    enum Mode: String, CaseIterable { case personal, groups }

    /// Is this habit the one a running group streak of mine is linked to?
    func inGroup(_ habit: Habit.ID) -> Bool {
        model.todaySharedStreaks.contains { s in
            s.endedDay == nil && s.members.contains { $0.memberID == model.myMemberID() && $0.habitID == habit && $0.leftDay == nil }
        }
    }

    /// The habits the current switch position shows. A habit is in exactly one of the two lists.
    var modeHabits: [Habit] {
        guard let mode else { return model.todayHabits }
        return model.todayHabits.filter { inGroup($0.id) == (mode == .groups) }
    }

    var hasPersonalHabits: Bool { model.todayHabits.contains { !inGroup($0.id) } }
    var hasGroups: Bool { model.todaySharedStreaks.contains { $0.endedDay == nil } }

    /// Where the switch starts when the person never chose: Groups only when they have groups and no personal habit.
    static func defaultMode(hasPersonal: Bool, hasGroups: Bool) -> Mode { hasGroups && !hasPersonal ? .groups : .personal }

    // MARK: Output value types

    enum ExceptionTag: Equatable { case excused, pending }

    /// The streak unit for labels. Mirrors the habit's schedule period (nil = days).
    enum Unit: Equatable { case day, week, month, year
        init(_ period: Period?) {
            switch period { case .week: self = .week; case .month: self = .month; case .year: self = .year; case nil: self = .day }
        }
    }

    /// The shared streak on a habit card: who is in, the group number and how many met this period.
    struct SharedBadge: Equatable {
        var streakID: UUID
        var people: Int
        var together: Int
        var unit: Unit
        var met: Int
        var counted: Int
        /// D8: the group's best, shown after the current number.
        var best: Int = 0
        /// D9: how many of `counted` must meet (nil while fewer than 2 count).
        var needed: Int? = nil
    }

    /// Today's state of one habit card.
    enum Completion: Equatable {
        case incomplete          // due, not done
        case complete            // done today (or period target met)
        case sleepPending        // sleep: went to bed, settles in the morning
        case sleepFailed         // sleep: Screen Time said the night failed
        case limitUnder          // Screen Time limit: under the limit so far
        case limitOver           // Screen Time limit: over today, the streak is lost
        case limitPaused         // Screen Time limit: cannot judge today (no access)
        case limitNotStarted     // Screen Time limit: tracking starts tomorrow
    }

    struct HabitCard: Identifiable, Equatable {
        var id: Habit.ID
        var emoji: String
        var name: String
        var streak: Int
        var best: Int = 0
        var unit: Unit
        var completion: Completion
        var dueToday: Bool
        var atRisk: Bool
        var isSleep: Bool
        var exceptionTag: ExceptionTag?
        /// For a times-per-period habit: "done of target" this period, else nil.
        var periodProgress: (done: Int, target: Int)?
        /// Checked in today (for a period habit this is today's tick, not the period target).
        var doneToday: Bool = false
        /// Set when this habit is in a shared streak that this card speaks for (one card per habit, no second card below).
        var shared: SharedBadge? = nil
        /// Sleep habits: how the last finished night went (counted / not counted and why / excused).
        var sleepResult: SleepNightResult? = nil

        /// The one line under a sleep or Screen Time habit: its state, and why (the fire above says the rest).
        var stateLine: String? {
            switch completion {
            case .sleepPending: tr("Goodnight! Your streak goes up after you wake up.")
            case .sleepFailed: tr("📱 Phone used after bedtime. Last night did not count.")
            case .limitUnder: tr("📱 Under your limit so far. The day counts at 4 AM.")
            case .limitOver: tr("📱 Over your limit today. Your fire went out.")
            case .limitPaused: tr("⏸ Paused: needs Screen Time access")
            case .limitNotStarted: tr("📱 Tracking starts tomorrow")
            default: exceptionTag == .excused ? tr("Excused today. Your streak is safe.") : (isSleep ? sleepResult?.line : nil)
            }
        }

        /// The flame look for this card's small icon.
        var flame: FlameState {
            if exceptionTag == .excused { return .ice }
            if completion == .complete || completion == .sleepPending { return .done }
            if atRisk { return .atRisk }
            return .normal
        }

        static func == (a: HabitCard, b: HabitCard) -> Bool {
            a.id == b.id && a.emoji == b.emoji && a.name == b.name && a.streak == b.streak && a.unit == b.unit
            && a.completion == b.completion && a.dueToday == b.dueToday && a.atRisk == b.atRisk && a.isSleep == b.isSleep
            && a.exceptionTag == b.exceptionTag && a.periodProgress?.done == b.periodProgress?.done
            && a.periodProgress?.target == b.periodProgress?.target && a.best == b.best && a.doneToday == b.doneToday
            && a.shared == b.shared && a.sleepResult == b.sleepResult
        }
    }

    enum Hero: Equatable {
        case none                                   // no streak yet: gentle start state
        case streak(habitID: Habit.ID, emoji: String, name: String, value: Int, unit: Unit, best: Int, flame: FlameState)
    }

    /// Saves available to spend, and the cap, for the slots row next to the hero.
    var savesRow: (available: Int, cap: Int) { (model.savesAvailable, StreakSaves.cap) }


    // MARK: Hero

    /// The hero is the longest CURRENT streak among active habits (>=1 check-in), ties broken by the user's order.
    /// A unit difference does not rank: a 3-week streak outranks a 5-day one only by its number, as the brief shows a
    /// single number; we compare raw streak values, and on a tie keep list order.
    var hero: Hero {
        var best: (habit: Habit, value: Int)?
        for habit in modeHabits where model.isActive(habit: habit.id) {
            let v = model.current(habit: habit.id)
            guard v >= 1 else { continue }
            if best == nil || v > best!.value { best = (habit, v) }     // strict >: first in order wins ties
        }
        guard let pick = best else { return .none }
        return .streak(habitID: pick.habit.id, emoji: pick.habit.emoji, name: pick.habit.name,
                       value: pick.value, unit: Unit(model.streakPeriod(habit: pick.habit.id)),
                       best: model.best(habit: pick.habit.id), flame: heroFlame(card(pick.habit)))
    }

    /// The flame look for the hero: done when the hero habit is complete today, at-risk after the risk hour, else normal.
    private func heroFlame(_ c: HabitCard) -> FlameState {
        if c.exceptionTag == .excused { return .ice }          // a break day: the streak is safe, not done
        if c.completion == .complete { return .done }
        if c.atRisk { return .atRisk }
        return .normal
    }

    // MARK: Habit cards

    func groupHabitCard(_ habit: Habit) -> HabitCard { card(habit) }

    private func card(_ habit: Habit) -> HabitCard {
        let due = model.isDueToday(habit: habit.id)
        let streak = model.current(habit: habit.id)
        let isSleep = habit.sleep != nil
        let progress = model.periodProgress(habit: habit.id)
        let completion = completion(habit, due: due, isSleep: isSleep, progress: progress)
        let completed = completion != .incomplete             // a limit habit has nothing to do, so it is never "at risk"
        let excused = model.exceptionTag(habit: habit.id) == .excused
        // An excused day is never at risk: the break keeps the streak safe.
        let atRisk = !excused && AtRiskPolicy.isAtRisk(due: due, completedToday: completed, currentStreak: streak,
                                                       now: model.todayNow, calendar: model.todayCalendar,
                                                       dayStartHour: model.todayStartHour)
        return HabitCard(id: habit.id, emoji: habit.emoji, name: habit.name, streak: streak,
                         best: model.best(habit: habit.id), unit: Unit(model.streakPeriod(habit: habit.id)), completion: completion,
                         dueToday: due, atRisk: atRisk, isSleep: isSleep,
                         exceptionTag: model.exceptionTag(habit: habit.id),
                         periodProgress: progress.map { ($0.done, $0.target) },
                         doneToday: model.isCompletedToday(habit: habit.id),
                         shared: sharedBadge(for: habit.id),
                         sleepResult: isSleep ? model.sleepResult(habit: habit.id) : nil)
    }

    /// The shared streak (still running, I am in, nothing waiting on me) that this habit's card speaks for.
    private func sharedBadge(for habit: Habit.ID) -> SharedBadge? {
        guard let s = model.todaySharedStreaks.first(where: { s in
            s.endedDay == nil && s.members.contains { $0.memberID == model.myMemberID() && $0.habitID == habit && $0.leftDay == nil }
        }) else { return nil }
        let card = Self.sharedCard(s, model: model)
        guard !needsSection(s, card) else { return nil }
        let active = card.lines.filter { if case .progress = $0.kind { true } else { false } }
        return SharedBadge(streakID: s.id, people: card.lines.count, together: card.current, unit: card.unit,
                           met: card.tally?.done ?? active.filter(\.met).count, counted: card.tally?.of ?? active.count,
                           best: card.best, needed: card.tally?.needed)
    }

    /// A shared streak keeps its own card on Today only when it needs something no habit card can show: an answer is
    /// waiting (mine, or from the owner), nobody has joined yet, or my habit for it is gone.
    func needsSection(_ s: SharedStreak, _ card: SharedCard) -> Bool {
        if s.endedDay != nil { return false }
        let me = s.members.last { $0.memberID == model.myMemberID() && $0.leftDay == nil }
        if me == nil || !model.todayHabits.contains(where: { $0.id == me?.habitID }) { return true }   // habit deleted or unlinked
        if let pub = s.pub {
            if pub.joinState != .joined { return true }                                              // asked, declined, removed, leaving
            if pub.isOwner && !pub.requests.isEmpty { return true }                                  // someone is waiting for my Yes
        }
        if case .waiting = card.state { return true }                                                // invited, nobody in yet
        return false
    }

    private func completion(_ habit: Habit, due: Bool, isSleep: Bool,
                            progress: (done: Int, target: Int, period: Period)?) -> Completion {
        if let v = model.limitToday(habit: habit.id) {
            switch v {
            case .failed: return .limitOver
            case .paused: return .limitPaused
            case .notTracked: return .limitNotStarted
            case .pending, .passed: return .limitUnder
            }
        }
        if isSleep {
            switch model.sleepOutcome(habit: habit.id) {
            case .failed: return .sleepFailed
            case .pending, .notCheckedIn: return model.isCompletedToday(habit: habit.id) ? .sleepPending : .incomplete
            case .passed: return .complete
            case nil: return model.isCompletedToday(habit: habit.id) ? .sleepPending : .incomplete
            }
        }
        if let p = progress { return p.done >= p.target ? .complete : .incomplete }   // period target met = complete
        return model.isCompletedToday(habit: habit.id) ? .complete : .incomplete
    }

    /// Cards due today (or a period habit not yet met), shown in the main TODAY list.
    var dueCards: [HabitCard] {
        modeHabits.map(card).filter { c in
            if c.periodProgress != nil { return true }   // period habits stay in the main list until met (and then as complete)
            return c.dueToday
        }
    }

    /// Cards not due today (weekday / every-N off days), shown in a collapsed "Not due today" section.
    var notDueCards: [HabitCard] {
        modeHabits.map(card).filter { c in c.periodProgress == nil && !c.dueToday }
    }

    var hasNoHabits: Bool { modeHabits.isEmpty }

    // MARK: Header and sheet title

    enum DayPart: Equatable { case morning, afternoon, evening, night
        /// 5-11 morning, 12-16 afternoon, 17-20 evening, otherwise night (local hour).
        init(hour: Int) {
            switch hour {
            case 5..<12: self = .morning
            case 12..<17: self = .afternoon
            case 17..<21: self = .evening
            default: self = .night
            }
        }
    }

    var hour: Int { model.todayCalendar.component(.hour, from: model.todayNow) }

    var greeting: String { Self.greeting(DayPart(hour: hour), name: model.todayDisplayName) }

    static func greeting(_ part: DayPart, name: String?) -> String {
        let n = name?.trimmingCharacters(in: .whitespaces) ?? ""
        switch (part, n.isEmpty) {
        case (.morning, true): return tr("Good morning ✨")
        case (.afternoon, true): return tr("Good afternoon ✨")
        case (.evening, true): return tr("Good evening ✨")
        case (.night, true): return tr("Good night ✨")
        case (.morning, false): return tr("Good morning, \(n) ✨")
        case (.afternoon, false): return tr("Good afternoon, \(n) ✨")
        case (.evening, false): return tr("Good evening, \(n) ✨")
        case (.night, false): return tr("Good night, \(n) ✨")
        }
    }

    /// "3 habits · 2 to go": the habits in today's list, and how many still need something today. A period habit
    /// needs nothing once its target is met or it was ticked today; an excused habit needs nothing.
    var todayCounts: (habits: Int, toGo: Int) {
        let cards = dueCards
        let toGo = cards.filter { c in
            if c.exceptionTag == .excused { return false }
            if c.periodProgress != nil { return c.completion != .complete && !c.doneToday }
            return c.completion == .incomplete
        }.count
        return (cards.count, toGo)
    }

    /// The hero fire is lit while something is done or safe today and not failed: a sleep night after "Going to bed" until the
    /// phone check says otherwise, a Screen Time day while under the limit. A failed night or an over-limit day puts it out.
    var fireLit: Bool {
        let c = todayCounts
        let failed = dueCards.filter { [.sleepFailed, .limitOver].contains($0.completion) }.count
        return c.habits - c.toGo - failed > 0
    }

    /// "habit|day" of a violation whose dying fire has not played yet (the hero plays it once, then marks it shown).
    var dyingToken: String? {
        guard let t = model.pendingFireDeath(), let habit = t.split(separator: "|").first,
              modeHabits.contains(where: { $0.id.uuidString == String(habit) }) else { return nil }
        return t
    }



    // MARK: Shared streaks

    /// One person's line on a shared card. No rank: me first, then join order.
    struct SharedLine: Identifiable, Equatable {
        enum Kind: Equatable { case progress(done: Int, target: Int), joining, excused, away }
        var id: UUID
        var name: String
        var isMe: Bool
        var kind: Kind
        var met: Bool
        /// The mark after the name (🔥 / 💯 / ⌛ / none) and the person's own current streak for "🔥 12".
        var mark: StreakMark = .none
        var streak: Int = 0
        /// Their profile picture (nil: me, shown from my own choice, or an older build: initials).
        var avatar: Int? = nil
        /// The group's period (day, week ...): the number after the flame carries it ("🔥 4w").
        var unit: Unit = .day
        /// Checked in, but the number counts later ("sleep": after waking and the phone check).
        var pending: String? = nil

        /// "2/3" only when the person's target is more than 1 per period; for 1 the mark says it.
        var showsCount: Bool { if case .progress(_, let t) = kind { return t > 1 }; return true }
    }

    struct SharedCard: Identifiable, Equatable {
        var id: UUID
        var emoji: String
        var name: String
        var current: Int
        var best: Int
        var unit: Unit
        var state: SharedStreakState
        /// Every counted person has met the current period.
        var metTogether: Bool
        var lines: [SharedLine]
        /// The group total for times-per-period goals ("5 / 6"), clamped per person. Nil for day goals.
        var total: (done: Int, target: Int)?
        /// "2 of 3 done, needs 2" for the current period (nil while fewer than 2 count).
        var tally: Tally? = nil

        struct Tally: Equatable { var done: Int; var of: Int; var needed: Int }

        static func == (a: SharedCard, b: SharedCard) -> Bool {
            a.id == b.id && a.emoji == b.emoji && a.name == b.name && a.current == b.current && a.best == b.best
                && a.unit == b.unit && a.state == b.state && a.metTogether == b.metTogether && a.lines == b.lines
                && a.total?.done == b.total?.done && a.total?.target == b.total?.target && a.tally == b.tally
        }
    }

    /// - streaks: each person's own current streak by member ID (mine from my habit, others' from their published
    ///   FeedMarks), for the mark after their name.
    static func sharedCard(_ s: SharedStreak, _ st: SharedStreakStatus, streaks: [UUID: Int] = [:], pending: [UUID: String] = [:],
                           now: Date = Date()) -> SharedCard {
        let rows = st.currentPeriod?.progress ?? []
        // A rejoin is a new row: show each person once (the newest row for the same user).
        var seen = Set<String>()
        var unique: [SharedStreakProgress] = []
        for r in rows.reversed() {
            let key = r.userID ?? r.memberID.uuidString
            if seen.insert(key).inserted { unique.insert(r, at: 0) }
        }
        let lines = unique.map { r -> SharedLine in
            let kind: SharedLine.Kind = switch r.state {
            case .joining: .joining
            case .excused: .excused
            case .inactive: .away
            default: .progress(done: r.done, target: r.target)
            }
            let streak = streaks[r.memberID] ?? 0
            var mark = StreakMark.none
            if let p = st.currentPeriod?.period, r.state == .active || r.met {
                let zone = s.members.first { $0.memberID == r.memberID }.flatMap { TimeZone(identifier: $0.timeZoneID) } ?? .current
                mark = StreakMark.mark(checkedIn: r.met, streak: streak, now: now, deadline: p.end.end(in: zone))
            }
            return SharedLine(id: r.memberID, name: r.name, isMe: r.memberID == AppData.meID, kind: kind, met: r.met, mark: mark, streak: streak,
                              avatar: s.members.first { $0.memberID == r.memberID }?.avatar,
                              unit: Unit(s.goal.schedule.period),
                              pending: r.state == .joining && r.met ? "joining" : (r.met || pending[r.memberID] == "ahead" ? pending[r.memberID] : nil))
        }
        let ordered = lines.filter(\.isMe) + lines.filter { !$0.isMe }
        var total: (Int, Int)?
        if case .timesPerPeriod = s.goal.schedule {
            let counted = unique.filter { $0.state == .active }
            total = (counted.reduce(0) { $0 + $1.done }, counted.reduce(0) { $0 + $1.target })
        }
        let tally: SharedCard.Tally? = st.currentPeriod.flatMap { e in
            let t = SharedStreakRules.tally(e, rule: s.goal.rule(at: e.period.start))
            return t.needed.map { SharedCard.Tally(done: t.done, of: t.of, needed: $0) }
        }
        return SharedCard(id: s.id, emoji: s.goal.emoji, name: s.goal.name, current: st.current, best: st.best,
                          unit: Unit(s.goal.schedule.period), state: st.state,
                          metTogether: st.currentPeriod.map { $0.allMet && ($0.outcome == .open || $0.outcome == .succeeded) } ?? false,
                          lines: ordered, total: total, tally: tally)
    }

    /// The card as the app shows it: with each person's streak and the clock, for the marks after the names.
    static func sharedCard(_ s: SharedStreak, model: any TodayModeling) -> SharedCard {
        sharedCard(s, model.sharedStatus(s), streaks: model.memberStreaks(s), pending: model.memberPending(s), now: model.todayNow)
    }

    /// Every shared streak, as cards in the user's order (the caller shows 3 and "See all").
    /// Including ended ones (read-only history), for the "See all" list.

    var hasEndedShared: Bool { model.todaySharedStreaks.contains { $0.endedDay != nil } }

    /// The shared streaks that keep a card of their own on Today (see `needsSection`).
    var sharedCards: [SharedCard] {
        model.todaySharedStreaks.filter { $0.endedDay == nil }.compactMap { s in
            let card = Self.sharedCard(s, model: model)
            return needsSection(s, card) ? card : nil
        }
    }

    /// The one compact banner on Today: what needs the person, or nil when nothing does.
    struct NeedsYou: Equatable {
        /// The streak to open when exactly one needs something; nil opens the list.
        var streakID: UUID?
        var text: String
        var count: Int
    }

    var needsYou: NeedsYou? {
        let items = model.todaySharedStreaks.filter { $0.endedDay == nil }.compactMap { s -> (UUID, String)? in
            let card = Self.sharedCard(s, model: model)
            guard needsSection(s, card) else { return nil }
            return (s.id, needsText(s, card))
        }
        guard let first = items.first else { return nil }
        if items.count == 1 { return NeedsYou(streakID: first.0, text: first.1, count: 1) }
        return NeedsYou(streakID: nil, text: tr("Shared streaks: \(items.count) need you"), count: items.count)
    }

    private func needsText(_ s: SharedStreak, _ card: SharedCard) -> String {
        let me = s.members.last { $0.memberID == model.myMemberID() && $0.leftDay == nil }
        if me == nil || !model.todayHabits.contains(where: { $0.id == me?.habitID }) { return tr("1 shared streak needs a habit") }
        if let pub = s.pub {
            let owner = s.members.first { $0.userID == pub.ownerUserID }?.name ?? pub.ownerName ?? tr("the owner")
            if pub.isOwner && !pub.requests.isEmpty {
                return pub.requests.count == 1 ? tr("1 person wants to join \(s.goal.name)") : tr("\(String(pub.requests.count)) people want to join \(s.goal.name)")
            }
            switch pub.joinState {
            case .requested: return tr("Waiting for \(owner) to say yes")
            case .declined: return tr("\(owner) did not let you in")
            case .removed: return tr("You were taken out of \(s.goal.name)")
            default: break
            }
        }
        return tr("Nobody has joined \(s.goal.name) yet")
    }

    /// A group with no card under Today > Groups, shown as a plain row there.
    struct OtherGroup: Identifiable, Equatable { var id: UUID; var title: String; var note: String }

    /// Groups that get no card under Groups: ended, no habit linked on this phone, a request waiting, or an answer.
    var otherGroups: [OtherGroup] {
        let shown = Set(groupCards.map(\.id))
        return model.todaySharedStreaks.filter { !shown.contains($0.id) }.map { s in
            OtherGroup(id: s.id, title: "\(s.goal.emoji) \(s.goal.name)",
                       note: s.endedDay != nil ? tr("Ended") : needsText(s, Self.sharedCard(s, model: model)))
        }
    }
}

extension TodayModeling {
    func sleepResult(habit: Habit.ID) -> SleepNightResult? { nil }
    func pendingFireDeath() -> String? { nil }
    func markFireShown(_ token: String) {}
    func memberStreaks(_ s: SharedStreak) -> [UUID: Int] { [:] }
    func memberPending(_ s: SharedStreak) -> [UUID: String] { [:] }
}

// MARK: Groups list (Today > Groups)

/// The one status line on a group card, from the strict-majority tally. Pure, so every case has a test.
struct GroupStatus: Equatable {
    enum Tone: Equatable { case safe, needsMore, atRisk, neutral }
    var done: Int
    var of: Int
    /// People still needed for this period (nil when safe or paused).
    var more: Int?
    var tone: Tone

    /// - tally: met / counted / needed for the current period (needed nil while fewer than 2 count).
    /// - deadline: the end of the current period in my zone; nil for sleep groups (a night counts until the morning,
    ///   so it is never shown red from the clock).
    static func make(state: SharedStreakState, tally: TodayViewModel.SharedCard.Tally?, now: Date, deadline: Date?) -> GroupStatus {
        switch state {
        case .waiting, .paused, .ended, .unsupported:
            return GroupStatus(done: tally?.done ?? 0, of: tally?.of ?? 0, more: nil, tone: .neutral)
        case .active, .broken: break
        }
        guard let t = tally else { return GroupStatus(done: 0, of: 0, more: nil, tone: .neutral) }
        if t.done >= t.needed { return GroupStatus(done: t.done, of: t.of, more: nil, tone: .safe) }
        let near = deadline.map { now < $0 && now >= $0.addingTimeInterval(-StreakMark.nearWindow) } ?? false
        return GroupStatus(done: t.done, of: t.of, more: t.needed - t.done, tone: near ? .atRisk : .needsMore)
    }
}

extension TodayViewModel {
    struct GroupCard: Identifiable {
        var id: UUID { shared.id }
        var shared: SharedCard
        /// My linked habit's card (its name, and the check-in when I still need to do it).
        var habit: HabitCard
        var members: Int
        var status: GroupStatus
        var weekly: Bool
    }

    /// One card per running group I am in, in the order of my habits.
    var groupCards: [GroupCard] {
        let me = model.myMemberID()
        return model.todayHabits.flatMap { h -> [GroupCard] in
            model.todaySharedStreaks.filter { s in
                s.endedDay == nil && s.members.contains { $0.memberID == me && $0.habitID == h.id && $0.leftDay == nil }
            }.map { s in groupCard(s, habit: h) }
        }
    }

    private func groupCard(_ s: SharedStreak, habit h: Habit) -> GroupCard {
            let st = model.sharedStatus(s)
            let shared = Self.sharedCard(s, st, streaks: model.memberStreaks(s), now: model.todayNow)
            var weekly = false
            if case .timesPerPeriod = s.goal.schedule { weekly = true }
            let deadline: Date? = h.sleep != nil ? nil : st.currentPeriod?.period.end.end(in: model.todayCalendar.timeZone)
            return GroupCard(shared: shared, habit: groupHabitCard(h), members: shared.lines.count,
                             status: GroupStatus.make(state: shared.state, tally: shared.tally, now: model.todayNow, deadline: deadline),
                             weekly: weekly)
    }

    /// "3 groups · Daily streaks together".
    static func groupsSubtitle(count: Int, anyWeekly: Bool) -> String {
        let n = count == 1 ? tr("1 group") : tr("\(count) groups")
        return n + " · " + (anyWeekly ? tr("Streaks together") : tr("Daily streaks together"))
    }
}
