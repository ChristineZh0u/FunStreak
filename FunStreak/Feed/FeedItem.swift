import CryptoKit
import Foundation

/// Feed F1 (docs/FEED_PLAN.md 1, v2): what the Feed shows is DERIVED on each phone from data every phone already syncs
/// (member results, the hub roster and ledger) plus the writer's own milestone marks. No new record per item.
struct FeedItem: Identifiable, Hashable {
    enum Kind: String, Hashable { case milestone, best, togetherMilestone, togetherBest, joined, checkin, personal }

    var id: String                    // the item key: same on every phone
    var kind: Kind
    var streakID: UUID
    var userID: UserID?               // nil for together items
    var name: String                  // the person (or the streak, for together items)
    var day: LocalDay                 // the writer's day
    var n: Int
    var unit: TodayViewModel.Unit
    var isMe: Bool
    var photo: SharedPhoto? = nil
    /// A personal post (a check-in note or photo kept on this iPhone only; `streakID` then holds the habit's ID).
    var personal: PersonalPost? = nil
    /// The real time of the event when the data carries one (a join: the roster's `joinedAt`). Never changes after the fact.
    var at: Date? = nil
    /// The person's habit behind a check-in (theirs, from their member record): the same habit in two groups is one event.
    var habitID: UUID? = nil

    /// Order inside one day (finding 20): milestones and bests, then joins, then check-ins with a photo, then the rest.
    var rank: Int {
        switch kind {
        case .togetherMilestone, .milestone: 0
        case .togetherBest, .best: 1
        case .joined: 2
        case .checkin: photo == nil ? 4 : 3
        case .personal: 3
        }
    }
}

enum FeedKey {
    /// SHA256(streak | kind | user | stint | day | n | unit), 12 bytes, base64url. No times, generations or record names,
    /// so the key survives key rotation and reinstall and is equal on every phone (v2 #6, #7).
    static func make(_ streak: UUID, _ kind: FeedItem.Kind, user: UserID?, stint: Int, day: LocalDay, n: Int,
                     unit: TodayViewModel.Unit) -> String {
        let text = "fs-feed-v1|\(streak.uuidString.lowercased())|\(kind.rawValue)|\(user ?? "-")|\(stint)|\(day)|\(n)|\(unit)"
        return JoinLink.b64url(Data(SHA256.hash(data: Data(text.utf8)).prefix(12)))
    }
}

/// My own milestone facts, written by my phone into my sealed member record (others cannot count a 100-day run from
/// 60 days of results). A pure function of my local history, recomputed on every publish (v2 #5).
struct FeedMarks: Codable, Hashable {
    struct Mark: Codable, Hashable {
        var kind: String          // "m" milestone, "b" new best
        var n: Int
        var day: LocalDay
    }
    var cur: Int
    var best: Int
    var marks: [Mark]
    /// Why `cur` does not include today's check-in yet: "sleep" = the night counts after waking and the phone check. Optional and
    /// sealed like the rest; older builds ignore it. Never says why a night failed.
    var pending: String? = nil

    static let window = 30
    static let maxMarks = 20
    static let bestFrom = 5

    static func isMilestone(_ n: Int) -> Bool { n == 7 || n == 30 || (n >= 100 && n % 100 == 0) }

    /// `value(d)`: my current and best streak as of the end of day `d` (from full local history).
    static func make(today: LocalDay, value: (LocalDay) -> (cur: Int, best: Int)) -> FeedMarks {
        var marks: [Mark] = []
        var prev = value(today.adding(-window))
        // "New best" only when a run passes an EARLIER run's best (the first run never marks): `behind` says this run
        // was below the best at some point.
        var behind = prev.cur < prev.best
        for k in stride(from: window - 1, through: 0, by: -1) {
            let d = today.adding(-k)
            let v = value(d)
            if v.cur < prev.cur { behind = v.cur < v.best }                       // a new run started (or a break)
            if v.cur > prev.cur && isMilestone(v.cur) { marks.append(Mark(kind: "m", n: v.cur, day: d)) }
            else if v.best > prev.best && v.cur == v.best && behind && v.best >= bestFrom {
                marks.append(Mark(kind: "b", n: v.best, day: d))
                behind = false
            }
            if v.cur < v.best { behind = true }
            prev = v
        }
        let now = value(today)
        return FeedMarks(cur: now.cur, best: now.best, marks: Array(marks.suffix(maxMarks)))
    }

    /// A reader keeps only marks that make sense (finding 5): known kind, a sane number, a day in the window.
    func valid(today: LocalDay) -> [Mark] {
        marks.prefix(Self.maxMarks).filter { m in
            m.day >= today.adding(-Self.window) && m.day <= today.adding(1) &&
                ((m.kind == "m" && Self.isMilestone(m.n)) || (m.kind == "b" && (Self.bestFrom...3650).contains(m.n)))
        }
    }
}

/// Builds the Feed from local data. Pure: the same inputs give the same items on every phone.
enum FeedBuilder {
    static let window = 30
    /// A together period counts only once it ended this many days ago (late check-ins can still change it, v2 #6).
    static let finalAfterDays = 2
    static let maxItems = 200

    struct Input {
        var streaks: [SharedStreak]
        var results: [DayResult]
        var myMarks: [UUID: FeedMarks]          // streak -> my marks (computed now on this phone)
        var photos: [UUID: [SharedPhoto]]       // streak -> visible photos (mine and others')
        var hidden: Set<UserID>
        var today: LocalDay
        var meName: String
        var rules: SharedStreakRules
        var personal: [PersonalPost] = []        // my posts on habits that are not in a shared streak (this iPhone only)
        /// When this phone first saw each item (`feedFirstSeen`): the post time of items that carry no time of their own.
        var seen: [String: Date] = [:]
    }

    static func items(_ input: Input) -> [FeedItem] {
        var out: [FeedItem] = []
        let from = input.today.adding(-(window - 1)), to = input.today.adding(1)
        for s in input.streaks {
            guard let pub = s.pub, pub.joinState == .joined || pub.joinState == .ended else { continue }
            if pub.joinState == .ended, let end = s.endedDay, end.adding(window) < input.today { continue }
            let unit = TodayViewModel.Unit(s.goal.schedule.period)
            let photos = input.photos[s.id] ?? []
            func add(_ kind: FeedItem.Kind, user: UserID?, stint: Int, day: LocalDay, n: Int, name: String, isMe: Bool, at: Date? = nil,
                     habit: UUID? = nil) {
                guard day >= from, day <= to, user.map({ !input.hidden.contains($0) }) ?? true else { return }
                var item = FeedItem(id: FeedKey.make(s.id, kind, user: user, stint: stint, day: day, n: n, unit: unit), kind: kind,
                                    streakID: s.id, userID: user, name: name, day: day, n: n, unit: unit, isMe: isMe, at: at)
                item.habitID = habit
                if kind == .checkin, let user { item.photo = photos.last { $0.userID == user && $0.day == day } }
                out.append(item)
            }
            // Check-ins: mine and every member's, success days only (no shaming: misses make no item).
            for m in s.members {
                let isMe = m.memberID == AppData.meID
                guard let user = isMe ? pub.myUserID : m.userID else { continue }
                let stint = pub.roster.last { $0.userID == user && $0.joinDay == m.joinDay }?.stint ?? 0
                let name = isMe ? input.meName : m.name
                for r in input.results where r.memberID == m.memberID && r.habitID == m.habitID && r.isSuccess
                    && r.day >= m.joinDay && (m.leftDay.map { r.day <= $0 } ?? true) {
                    add(.checkin, user: user, stint: stint, day: r.day, n: 0, name: name, isMe: isMe, habit: m.habitID)
                }
                // Personal milestones and bests: my marks from this phone, others' from their member record.
                let marks = isMe ? input.myMarks[s.id] : s.feedMarks[user]
                for mk in marks?.valid(today: input.today) ?? [] {
                    add(mk.kind == "m" ? .milestone : .best, user: user, stint: stint, day: mk.day, n: mk.n, name: name, isMe: isMe)
                }
            }
            // Joins (not mine).
            for e in pub.roster where e.userID != pub.myUserID && e.state != .pending && e.state != .declined {
                add(.joined, user: e.userID, stint: e.stint, day: e.joinDay, n: 0, name: Limits.clean(e.name, max: 40), isMe: false, at: e.joinedAt)
            }
            // Together milestones and bests from the owner's ledger, final periods only.
            for t in together(s, rules: input.rules, today: input.today) {
                add(t.best ? .togetherBest : .togetherMilestone, user: nil, stint: 0, day: t.day, n: t.n, name: s.goal.name, isMe: false)
            }
        }
        // Personal posts (this iPhone only): shown with "Only you", never counted as shared activity.
        for p in input.personal where p.day >= from && p.day <= to {
            out.append(FeedItem(id: FeedKey.make(p.habitID, .personal, user: nil, stint: 0, day: p.day, n: 0, unit: .day), kind: .personal,
                                streakID: p.habitID, userID: nil, name: input.meName, day: p.day, n: 0, unit: .day, isMe: true, personal: p))
        }
        // One item per key (a person listed twice after a rejoin derives the same check-in once).
        var seen = Set<String>()
        let unique = out.filter { seen.insert($0.id).inserted }
        return Array(unique.sorted { a, b in
            let da = min(a.day, input.today), db = min(b.day, input.today)       // a day ahead shows under Today (v2 #7)
            if da != db { return da > db }
            // Newest first inside a day, by when it was posted (a photo post has its own time, the rest the time this phone first
            // saw it). Likes and comments never move an item. Equal or unknown times fall back to the old kind order.
            let ta = postTime(a, input.seen), tb = postTime(b, input.seen)
            if ta != tb { return ta > tb }
            if a.rank != b.rank { return a.rank < b.rank }
            return a.id < b.id
        }.prefix(maxItems))
    }

    /// When an item was posted: its own time (a join's roster time, a photo's time), else when this phone first saw it, else unknown.
    static func postTime(_ i: FeedItem, _ seen: [String: Date]) -> Date {
        i.at ?? i.photo.map(\.createdAt).flatMap { $0 == .distantPast ? nil : $0 } ?? seen[i.id] ?? .distantPast
    }

    /// Successes in a row over the ledger (paused and waiting neither add nor break, like `SharedStreakRules.fold`).
    static func together(_ s: SharedStreak, rules: SharedStreakRules, today: LocalDay) -> [(day: LocalDay, n: Int, best: Bool)] {
        var out: [(LocalDay, Int, Bool)] = []
        var current = 0, bestBefore = 0, bestNow = 0
        let lastFinal = today.adding(-finalAfterDays)
        for run in rules.effectiveLedger(s) {
            switch run.outcome {
            case .broken:
                current = 0
                bestBefore = bestNow
            case .paused, .waiting:
                continue
            case .succeeded:
                let periods = SharedStreakPeriods.periods(goal: s.goal, from: run.first, through: run.last)
                for p in periods.prefix(run.count) {
                    guard p.end <= lastFinal else { return out }
                    current += 1
                    if FeedMarks.isMilestone(current) { out.append((p.end, current, false)) }
                    else if current == bestBefore + 1 && current >= FeedMarks.bestFrom && bestBefore > 0 { out.append((p.end, current, true)) }
                    bestNow = max(bestNow, current)
                }
            }
        }
        return out
    }
}
