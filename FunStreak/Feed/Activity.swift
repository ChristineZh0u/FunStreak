import Foundation
import SwiftUI
import UserNotifications

/// `tr` under another name, for places where a struct has its own `tr` property.
func appTr(_ value: String.LocalizationValue) -> String { tr(value) }

// MARK: - The pure part: what happened on my posts, and which of it deserves a notification

/// One thing that happened that I care about. Built from the likes and comments this phone already syncs; no new records.
struct ActivityEvent: Identifiable, Hashable {
    enum Kind: String, Hashable {
        case like               // someone liked my post
        case comment            // someone commented on my post
        case alsoComment        // someone commented on a post (not mine) that I commented on
        case post               // someone checked in (only for notifications: the Activity list does not show these)
        case nudge              // someone in my group reminded me to check in (notifications only)
    }
    var id: String              // kind|streak|item|user|comment, equal on every build of the same data
    var kind: Kind
    var streakID: UUID
    var item: String            // the feed item key (the post)
    var userID: UserID          // who did it
    var name: String
    var text: String?           // the comment
    var at: Date
    var streakName: String      // "Read": what the post was about
    var ownerName: String       // whose post (for alsoComment)

    /// The thread: all events about one post.
    var threadID: String {
        switch kind {
        case .post: "posts-\(streakID.uuidString.lowercased())"
        case .nudge: "nudge-\(streakID.uuidString.lowercased())"
        default: "post-\(streakID.uuidString.lowercased())-\(item)"
        }
    }
}

/// What the builder needs to know about one post in the Feed.
struct ActivityPost: Hashable {
    var item: String
    var streakID: UUID
    var ownerID: UserID?
    var ownerName: String
    var isMine: Bool
}

enum ActivityBuilder {
    struct Input {
        var me: [UUID: UserID]                                      // streak -> my user id
        var posts: [ActivityPost]
        var likes: [UUID: [UserID: [String: FeedLike]]]
        var comments: [UUID: [UserID: [String: FeedComment]]]       // everyone's (mine included)
        var names: [UUID: [UserID: String]]
        var streakNames: [UUID: String]
        var approved: [UUID: Set<UserID>]
        var hidden: Set<UserID>
        var blocks: (String) -> Bool = { CommentFilter.blocks($0) }
        var now: Date = .distantFuture                              // events dated after this are shown as "now" (a phone with its clock ahead)
    }

    static let maxEvents = 100

    /// New check-ins from other people, for notifications only (the Activity list stays as it is). Never my own, never hidden
    /// or no longer approved people, never a note the word filter blocks, and only today's and yesterday's (a late sync of an
    /// old day is not news).
    static func postEvents(_ items: [FeedItem], approved: [UUID: Set<UserID>], streakNames: [UUID: String], hidden: Set<UserID>,
                           seen: [String: Date], today: LocalDay, now: Date,
                           blocks: (String) -> Bool = { CommentFilter.blocks($0) }) -> [ActivityEvent] {
        items.compactMap { i in
            guard i.kind == .checkin, !i.isMe, let u = i.userID, approved[i.streakID]?.contains(u) == true, !hidden.contains(u),
                  i.day >= today.adding(-1) else { return nil }
            var note = i.photo?.caption
            if let t = note { if blocks(t) { return nil }; if t.isEmpty { note = nil } }
            let t = FeedBuilder.postTime(i, seen)
            return ActivityEvent(id: "post|\(i.streakID)|\(i.id)", kind: .post, streakID: i.streakID, item: i.id, userID: u, name: i.name,
                                 text: note, at: t == .distantPast ? now : min(t, now), streakName: streakNames[i.streakID] ?? "", ownerName: i.name)
        }
    }

    /// Newest first. Never my own actions, never hidden or no longer approved people, never text the word filter blocks,
    /// never a deleted comment or a like that was taken back.
    static func events(_ input: Input) -> [ActivityEvent] {
        var out: [ActivityEvent] = []
        for post in input.posts {
            guard let me = input.me[post.streakID] else { continue }
            let approved = input.approved[post.streakID] ?? []
            let names = input.names[post.streakID] ?? [:]
            let streakName = input.streakNames[post.streakID] ?? ""
            func ok(_ u: UserID) -> Bool { u != me && approved.contains(u) && !input.hidden.contains(u) }
            // Likes on my posts.
            if post.isMine {
                for (u, likes) in input.likes[post.streakID] ?? [:] where ok(u) {
                    guard let l = likes[post.item], l.on else { continue }
                    out.append(ActivityEvent(id: "like|\(post.streakID)|\(post.item)|\(u)", kind: .like, streakID: post.streakID, item: post.item,
                                             userID: u, name: names[u] ?? "", text: nil, at: min(l.at, input.now), streakName: streakName, ownerName: post.ownerName))
                }
            }
            // Comments on my posts, and on posts where I also commented.
            let all = input.comments[post.streakID] ?? [:]
            let iCommentedHere = (all[me] ?? [:]).values.contains { $0.item == post.item && !$0.deleted }
            guard post.isMine || iCommentedHere else { continue }
            for (u, cs) in all where ok(u) {
                for (cid, c) in cs where c.item == post.item && !c.deleted {
                    guard let text = c.text, !text.isEmpty, !input.blocks(text) else { continue }
                    out.append(ActivityEvent(id: "comment|\(post.streakID)|\(post.item)|\(u)|\(cid)", kind: post.isMine ? .comment : .alsoComment,
                                             streakID: post.streakID, item: post.item, userID: u, name: names[u] ?? "", text: text, at: min(c.at, input.now),
                                             streakName: streakName, ownerName: post.ownerName))
                }
            }
        }
        return Array(out.sorted { ($0.at, $0.id) > ($1.at, $1.id) }.prefix(maxEvents))
    }

    /// First launch of the build that has the bell: what is already there is not news, so "seen" starts now.
    static func initialSeen(stored: Date?, now: Date) -> Date { stored ?? now }

    static func unread(_ events: [ActivityEvent], since seen: Date?) -> Int {
        guard let seen else { return events.count }
        return events.filter { $0.at > seen }.count
    }
}

/// The three notification switches (all on by default). The old single "Likes and comments" value moves into Likes and Comments.
struct NotifySwitches: Equatable {
    var posts = true, likes = true, comments = true, nudges = true

    static let postsKey = "notifyNewPosts", likesKey = "notifyLikes", commentsKey = "notifyComments", oldKey = "notifyLikesComments"
    static let nudgesKey = "notifyNudges"

    func allows(_ kind: ActivityEvent.Kind) -> Bool {
        switch kind {
        case .post: posts
        case .like: likes
        case .comment, .alsoComment: comments
        case .nudge: nudges
        }
    }

    /// Run once before the switches are read: copies the old value into the new keys (only when they were never set), then drops it.
    static func migrate(_ d: UserDefaults = .standard) {
        guard let old = d.object(forKey: oldKey) as? Bool else { return }
        if d.object(forKey: likesKey) == nil { d.set(old, forKey: likesKey) }
        if d.object(forKey: commentsKey) == nil { d.set(old, forKey: commentsKey) }
        d.removeObject(forKey: oldKey)
    }

    static func read(_ d: UserDefaults = .standard) -> NotifySwitches {
        migrate(d)
        return NotifySwitches(posts: d.object(forKey: postsKey) as? Bool ?? true, likes: d.object(forKey: likesKey) as? Bool ?? true,
                              comments: d.object(forKey: commentsKey) as? Bool ?? true, nudges: d.object(forKey: nudgesKey) as? Bool ?? true)
    }
}

/// A local notification to post.
struct ActivityNote: Equatable {
    var thread: String
    var streakID: UUID
    var item: String
    var title: String
    var body: String
    var ids: [String]
}

enum ActivityNotifier {
    static let burstWindow: TimeInterval = 120

    /// State kept on this phone between syncs.
    struct State: Codable, Equatable {
        var notified: [String: Date] = [:]          // event id -> when it was announced or skipped; kept 35 days (the list shows 30)
        var lastPostedAt: [String: Date] = [:]      // thread -> when a notification for it was last posted
        var startedAt: Date? = nil                  // the first run only records what is already there
        var postsStarted: Date? = nil               // the same for new-post alerts (a build that had none starts with a quiet baseline)

        init() {}
        private enum Keys: String, CodingKey { case notified, lastPostedAt, startedAt, postsStarted }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            if let m = try? c.decode([String: Date].self, forKey: .notified) { notified = m }
            else if let old = try? c.decode([String].self, forKey: .notified) {          // the first build 132 format: a plain set
                notified = Dictionary(old.map { ($0, Date()) }, uniquingKeysWith: { a, _ in a })
            }
            lastPostedAt = (try? c.decode([String: Date].self, forKey: .lastPostedAt)) ?? [:]
            startedAt = try? c.decode(Date.self, forKey: .startedAt)
            postsStarted = try? c.decode(Date.self, forKey: .postsStarted)
        }
    }
    static let keepIDs: TimeInterval = 35 * 86400

    /// Decides what to post now. Pure: the caller keeps `state`. Rules:
    ///  - the first run posts nothing (old activity is not news);
    ///  - an event is announced once; one notification per post per 2 minutes (a burst waits for the next sync and becomes one);
    ///  - several events in one post become one summary line;
    ///  - nothing when the switch is off, or while the app is in front (the Activity dot shows it): those are marked as seen.
    static func plan(events all: [ActivityEvent], state: inout State, now: Date, enabled: Bool, appActive: Bool,
                     commentsRead: Bool = true, switches: NotifySwitches = NotifySwitches(), text: Text = .current) -> [ActivityNote] {
        // Other people's comments live in memory. Until they were read in this launch, comments are not decided at all
        // (they are not "new", they are just not loaded yet), and the first-run baseline waits for them.
        var events = all
        if !commentsRead {
            guard state.startedAt != nil else { return [] }
            events = all.filter { $0.kind != .comment && $0.kind != .alsoComment && $0.kind != .nudge }   // read with the comments
        }
        if state.startedAt == nil {
            state.startedAt = now
            state.postsStarted = now
            for e in events { state.notified[e.id] = now }
            return []
        }
        if state.postsStarted == nil {                  // first run of the build with new-post alerts: what is there is not news
            state.postsStarted = now
            for e in events where e.kind == .post { state.notified[e.id] = now }
        }
        // Old ids go by age only, never because the event is missing from the list now.
        state.notified = state.notified.filter { now.timeIntervalSince($0.value) < keepIDs }
        var fresh = events.filter { state.notified[$0.id] == nil }
        guard !fresh.isEmpty else { return [] }
        if !enabled || appActive {
            for e in fresh { state.notified[e.id] = now }
            return []
        }
        // A kind whose switch is off is skipped for good (turning it on later does not announce the old ones).
        for e in fresh where !switches.allows(e.kind) { state.notified[e.id] = now }
        fresh = fresh.filter { switches.allows($0.kind) }
        guard !fresh.isEmpty else { return [] }
        var notes: [ActivityNote] = []
        for (thread, group) in Dictionary(grouping: fresh, by: \.threadID) {
            if let last = state.lastPostedAt[thread], now.timeIntervalSince(last) < burstWindow { continue }   // wait: a burst is one note
            let sorted = group.sorted { ($0.at, $0.id) < ($1.at, $1.id) }
            let note = text.note(for: sorted)
            notes.append(note)
            for e in sorted { state.notified[e.id] = now }
            state.lastPostedAt[thread] = now
        }
        state.lastPostedAt = state.lastPostedAt.filter { now.timeIntervalSince($0.value) < 3600 }
        return notes.sorted { $0.thread < $1.thread }
    }

    /// The words. A struct so tests can ask for the English text without the phone's language.
    struct Text {
        var tr: (String.LocalizationValue) -> String
        static let current = Text(tr: { appTr($0) })

        func name(_ e: ActivityEvent) -> String { e.name.isEmpty ? tr("Someone") : e.name }

        /// "Mia", "Mia and 1 other", "Mia and 2 others": the newest person first, each person once.
        func people(_ events: [ActivityEvent]) -> String {
            let c = events.last!, others = Set(events.map(\.userID)).count - 1
            return others == 0 ? name(c) : (others == 1 ? tr("\(name(c)) and 1 other") : tr("\(name(c)) and \(String(others)) others"))
        }

        func note(for events: [ActivityEvent]) -> ActivityNote {
            let first = events[0]
            if first.kind == .nudge {
                let c = events.last!
                return ActivityNote(thread: first.threadID, streakID: first.streakID, item: c.item,
                                    title: first.streakName.isEmpty ? "Fun Streak" : first.streakName,
                                    body: tr("\(people(events)) nudged you to check in"), ids: events.map(\.id))
            }
            if first.kind == .post {
                let c = events.last!
                var body = tr("\(people(events)) checked in")
                if Set(events.map(\.userID)).count == 1, let t = c.text, !t.isEmpty { body = tr("\(people(events)) checked in: \("“" + t + "”")") }
                return ActivityNote(thread: first.threadID, streakID: first.streakID, item: c.item,
                                    title: first.streakName.isEmpty ? "Fun Streak" : first.streakName, body: body, ids: events.map(\.id))
            }
            let likes = events.filter { $0.kind == .like }, comments = events.filter { $0.kind != .like }
            var parts: [String] = []
            var title = "Fun Streak"
            if !comments.isEmpty {
                let c = comments.last!
                let others = Set(comments.map(\.userID)).count - 1
                let who = others == 0 ? name(c) : (others == 1 ? tr("\(name(c)) and 1 other") : tr("\(name(c)) and \(String(others)) others"))
                let quote = "“" + (c.text ?? "") + "”"
                if c.kind == .comment { parts.append(tr("\(who) commented on your post: \(quote)")) }
                else { parts.append(tr("\(who) also commented on \(c.ownerName)'s post: \(quote)")) }
            }
            if !likes.isEmpty {
                let last = likes.last!, others = Set(likes.map(\.userID)).count - 1
                let who = others == 0 ? name(last) : (others == 1 ? tr("\(name(last)) and 1 other") : tr("\(name(last)) and \(String(others)) others"))
                parts.append(tr("\(who) liked your check-in"))
            }
            title = first.streakName.isEmpty ? title : first.streakName
            return ActivityNote(thread: first.threadID, streakID: first.streakID, item: first.item, title: title,
                                body: parts.joined(separator: "\n"), ids: events.map(\.id))
        }
    }
}

// MARK: - The app side

extension AppModel {
    private static let seenKey = "activitySeenAt", stateKey = "activityNotifyState"

    /// Nudges to me today, for notifications only: from approved, not hidden members, and only while I have not checked in.
    func nudgeEvents() -> [ActivityEvent] {
        guard let cache = publicSync?.nudgeCache else { return [] }
        let hidden = Set(data.hiddenPhotoCreators)
        var out: [ActivityEvent] = []
        for s in data.sharedStreaks {
            guard let pub = s.pub, pub.joinState == .joined, let nudges = cache[s.id] else { continue }
            let me = s.members.last { $0.memberID == AppData.meID && $0.leftDay == nil }
            if let me, isCheckedInToday(habit: me.habitID, member: AppData.meID) { continue }
            for (u, day) in nudges where day == todayKey && !hidden.contains(u) {
                guard let m = pub.roster.last(where: { $0.userID == u && $0.state == .approved }) else { continue }
                out.append(ActivityEvent(id: "nudge|\(s.id)|\(u)|\(day)", kind: .nudge, streakID: s.id, item: "nudge", userID: u,
                                         name: Limits.clean(m.name, max: 40), text: nil, at: currentTime, streakName: s.goal.name,
                                         ownerName: ""))
            }
        }
        return out
    }

    /// Check-ins by other people, for notifications only (see `ActivityBuilder.postEvents`).
    func newPostEvents() -> [ActivityEvent] {
        var approved: [UUID: Set<UserID>] = [:], names: [UUID: String] = [:]
        for s in data.sharedStreaks {
            guard let pub = s.pub, pub.joinState == .joined || pub.joinState == .ended else { continue }
            approved[s.id] = Set(pub.roster.filter { $0.state == .approved }.map(\.userID))
            names[s.id] = s.goal.name
        }
        // A friend in two of my groups with one habit: one "checked in" note, not one per group.
        var once = Set<String>()
        let items = feedItems.filter { $0.kind == .checkin }.filter { once.insert("\($0.userID ?? "-")|\($0.day)|\($0.habitID?.uuidString ?? "-")").inserted }
        return ActivityBuilder.postEvents(items, approved: approved, streakNames: names,
                                          hidden: Set(data.hiddenPhotoCreators), seen: data.feedFirstSeen, today: todayKey, now: currentTime)
    }

    func activityInput() -> ActivityBuilder.Input {
        var me: [UUID: UserID] = [:], names: [UUID: [UserID: String]] = [:], approved: [UUID: Set<UserID>] = [:]
        var streakNames: [UUID: String] = [:], likes: [UUID: [UserID: [String: FeedLike]]] = [:]
        var comments: [UUID: [UserID: [String: FeedComment]]] = [:]
        for s in data.sharedStreaks {
            guard let pub = s.pub, pub.joinState == .joined || pub.joinState == .ended else { continue }
            me[s.id] = pub.myUserID
            streakNames[s.id] = s.goal.name
            names[s.id] = Dictionary(pub.roster.map { ($0.userID, Limits.clean($0.name, max: 40)) }, uniquingKeysWith: { _, b in b })
            approved[s.id] = Set(pub.roster.filter { $0.state == .approved }.map(\.userID))
            likes[s.id] = s.reactions
            var cs = publicSync?.commentCache[s.id] ?? [:]
            cs[pub.myUserID] = pub.myComments
            comments[s.id] = cs
        }
        let posts = feedItems.filter { $0.kind != .personal }.compactMap { i -> ActivityPost? in
            guard me[i.streakID] != nil else { return nil }
            return ActivityPost(item: i.id, streakID: i.streakID, ownerID: i.userID, ownerName: i.name, isMine: i.isMe)
        }
        return ActivityBuilder.Input(me: me, posts: posts, likes: likes, comments: comments, names: names, streakNames: streakNames,
                                     approved: approved, hidden: Set(data.hiddenPhotoCreators), now: currentTime)
    }

    var activityEvents: [ActivityEvent] { ActivityBuilder.events(activityInput()) }

    var activitySeenAt: Date? {
        get {
            if LanguageChoice.seeded { return seenInMemory }
            let stored = UserDefaults.standard.object(forKey: Self.seenKey) as? Date
            if stored == nil { UserDefaults.standard.set(ActivityBuilder.initialSeen(stored: nil, now: currentTime), forKey: Self.seenKey) }   // first launch: existing events are read
            return ActivityBuilder.initialSeen(stored: stored, now: currentTime)
        }
        set {
            if LanguageChoice.seeded { seenInMemory = newValue }          // a UI-test run never keeps state on the simulator
            else { UserDefaults.standard.set(newValue, forKey: Self.seenKey) }
            objectWillChange.send()
        }
    }

    var activityUnread: Int { ActivityBuilder.unread(activityEvents, since: activitySeenAt) }

    func markActivitySeen() { activitySeenAt = currentTime }

    /// After a sync or a refresh: post local notifications for new likes and comments (see `ActivityNotifier.plan`).
    @MainActor
    func notifyAboutActivity() async {
        guard hasPublicStreaks else { return }
        var nudgedBy = Set<UserID>()                                         // one nudge note per friend, whatever the group
        let events = activityEvents + newPostEvents() + nudgeEvents().filter { nudgedBy.insert($0.userID).inserted }
        var state = (UserDefaults.standard.data(forKey: Self.stateKey)).flatMap { try? JSONDecoder().decode(ActivityNotifier.State.self, from: $0) } ?? .init()
        let notes = ActivityNotifier.plan(events: events, state: &state, now: currentTime, enabled: true,
                                          appActive: UIApplication.shared.applicationState == .active,
                                          commentsRead: commentsReadThisLaunch, switches: NotifySwitches.read())
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: Self.stateKey) }
        guard !notes.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        for n in notes {
            let c = UNMutableNotificationContent()
            c.title = n.title
            c.body = n.body
            c.sound = .default
            c.threadIdentifier = n.thread
            c.userInfo = ["activityStreak": n.streakID.uuidString, "activityItem": n.item]
            try? await center.add(UNNotificationRequest(identifier: "activity-\(n.thread)-\(Int(currentTime.timeIntervalSince1970))", content: c, trigger: nil))
        }
    }

    /// A tap on an activity notification or row: the Feed tab, with that post's comments open.
    @MainActor
    func openPost(streak: UUID, item: String) {
        pendingOpenPost = PendingPost(streak: streak, item: item)
        UserDefaults.standard.set(1, forKey: "selectedTab")
    }
}

struct PendingPost: Equatable { var streak: UUID; var item: String }

// MARK: - Screens

/// The bell on the Feed header, with the unread count.
struct ActivityBell: View {
    @EnvironmentObject private var model: AppModel
    let action: () -> Void

    var body: some View {
        let n = model.activityUnread
        Button(action: action) {
            Image(systemName: n > 0 ? "bell.badge.fill" : "bell").font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
                .frame(width: 44, height: 44)
                .overlay(alignment: .topTrailing) {
                    if n > 0 {
                        Text(verbatim: n > 9 ? "9+" : "\(n)").font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Theme.warn))
                            .offset(x: -2, y: 2).accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(PressEffectStyle())
        .accessibilityLabel(Text(tr("Activity")))
        .accessibilityValue(Text(verbatim: n > 0 ? tr("\(String(n)) new") : ""))
        .accessibilityIdentifier("activity-bell")
    }
}

/// Who liked and commented, newest first. The reliable list: a notification can be late, this never is.
struct ActivityView: View {
    @EnvironmentObject private var model: AppModel
    @State private var seenAtOpen: Date?

    var body: some View {
        let events = model.activityEvents
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if events.isEmpty {
                    CampfireCard {
                        VStack(spacing: Theme.Space.s) {
                            FlameImage(state: .normal, size: 48)
                            Text(tr("Nothing yet")).font(.headline).foregroundStyle(Theme.text)
                            Text(tr("Likes and comments on your check-ins show up here.")).font(.subheadline)
                                .foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("activity-empty")
                }
                ForEach(events) { e in
                    Button { model.openPost(streak: e.streakID, item: e.item) } label: { row(e, new: seenAtOpen.map { e.at > $0 } ?? true) }
                        .buttonStyle(PressEffectStyle())
                        .accessibilityIdentifier("activity-row")
                }
            }
            .padding(Theme.Space.l)
        }
        .background(Theme.page.ignoresSafeArea())
        .navigationTitle(tr("Activity"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { seenAtOpen = model.activitySeenAt; model.markActivitySeen() }
    }

    private func row(_ e: ActivityEvent, new: Bool) -> some View {
        let who = e.name.isEmpty ? tr("Someone") : e.name
        let said = e.text ?? ""
        let line: String = switch e.kind {
        case .like: tr("\(who) liked your check-in for \(e.streakName)")
        case .comment: tr("\(who) commented: “\(said)”")
        case .alsoComment: tr("\(who) also commented on \(e.ownerName)'s post: “\(said)”")
        case .post: tr("\(who) checked in")                       // never listed here; the notification only
        case .nudge: tr("\(who) nudged you to check in")
        }
        return HStack(alignment: .top, spacing: Theme.Space.m) {
            PersonAvatar(avatar: model.avatar(user: e.userID), name: who, seed: e.userID, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: line).font(.subheadline.weight(new ? .semibold : .regular)).foregroundStyle(Theme.text)
                    .multilineTextAlignment(.leading)
                Text(verbatim: FeedText.ago(e.at)).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
            if new { Circle().fill(Theme.warn).frame(width: 8, height: 8).padding(.top, 6).accessibilityHidden(true) }
        }
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Theme.card))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: line + ", " + FeedText.ago(e.at) + (new ? ", " + tr("new") : "")))
        .accessibilityHint(Text(tr("Opens the post")))
    }
}
