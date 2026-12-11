import SwiftUI

/// Feed F2 (docs/FEED_PLAN.md 6, v2): group activity across my shared streaks for the last 30 days. Campfire theme,
/// en + zh-Hans. Read only in F2; likes come in F3/F4.
struct FeedView: View {
    @EnvironmentObject private var model: AppModel
    @State private var filter: UUID?
    @State private var lastPull: Date = .distantPast
    @State private var showingActivity = false
    /// Items that arrived while the person was reading further down wait behind the "New posts" pill (the list does not jump).
    @State private var atTop = true
    @State private var heldAfter: Date?
    @State private var commenting: FeedItem?
    @State private var fixing: UUID?                       // the shared streak screen opened by the banner's "Fix"

    private var streaks: [SharedStreak] { model.data.sharedStreaks.filter { $0.pub != nil } }

    var body: some View {
        NavigationStack {
            let everything = model.feedItems
            let all = Self.visible(everything, heldAfter: heldAfter, seen: model.data.feedFirstSeen)
            let held = everything.count - all.count
            let items = filter.map { f in all.filter { $0.streakID == f } } ?? all
            ScrollView {
                GeometryReader { g in Color.clear.preference(key: FeedTopKey.self, value: g.frame(in: .named("feedScroll")).minY) }.frame(height: 0)
                CampfireHeader(title: tr("Feed")) { ActivityBell { showingActivity = true } }   // the same title spot as Today and Settings
                LazyVStack(alignment: .leading, spacing: Theme.Space.m) {
                    if streaks.count > 1 { pills }
                    if let error = model.sharingError {
                        // One calm line. The cause is on the streak screen (and in Settings > Debug report), not here.
                        HStack(spacing: Theme.Space.s) {
                            Text(tr("Could not refresh. Pull to try again.")).font(.footnote.weight(.semibold)).foregroundStyle(Theme.warn)
                                .accessibilityHint(Text(verbatim: error))
                            Spacer(minLength: 0)
                            if let id = model.sharingErrorStreak ?? streaks.first?.id {
                                Button(tr("Fix")) { fixing = id }.font(.footnote.weight(.semibold)).accessibilityIdentifier("feed-error-fix")
                            }
                        }
                        .accessibilityIdentifier("feed-error")
                    }
                    if streaks.isEmpty && items.isEmpty {
                        empty(tr("No shared streaks yet"), tr("Your shared streaks' activity shows up here, and so do your own photos and notes (only you see those). Make a shared streak on Today with +."))
                    } else if items.isEmpty {
                        empty(tr("Nothing yet"), tr("Check in to be the first."))
                    } else {
                        ForEach(days(items), id: \.day) { group in
                            Text(verbatim: header(group.day)).font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                                .textCase(.uppercase).accessibilityAddTraits(.isHeader)
                            ForEach(group.items) { item in
                                if item.kind == .personal { PersonalFeedCard(item: item) } else { FeedCard(item: item) }
                            }
                        }
                    }
                    if let at = model.lastSyncAt {
                        Text(tr("Updated \(DateText.shortTime(at))")).font(.caption2).foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding([.horizontal, .bottom], Theme.Space.l)
                .padding(.top, Theme.Space.s)
            }
            .coordinateSpace(name: "feedScroll")
            .onPreferenceChange(FeedTopKey.self) { y in
                let top = y > -8
                if top != atTop { atTop = top }
                if top, heldAfter != nil { heldAfter = nil }                  // back at the top: nothing is held any more
            }
            .onChange(of: everything.count) { old, new in
                // New items while reading further down: hold them behind the pill, keep what is on screen as it is.
                if !atTop, new > old, heldAfter == nil { heldAfter = Date(timeIntervalSinceNow: -1) }
            }
            .overlay(alignment: .top) {
                if held > 0 {
                    Button {
                        heldAfter = nil
                    } label: {
                        Label(held == 1 ? tr("1 new post") : tr("\(String(held)) new posts"), systemImage: "arrow.up")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 8).background(Capsule().fill(Theme.accent))
                    }
                    .padding(.top, 8)
                    .accessibilityIdentifier("feed-new-posts")
                }
            }
            .navigationDestination(item: $fixing) { SharedStreakDetailView(streakID: $0).environmentObject(model) }
            .navigationDestination(isPresented: $showingActivity) { ActivityView().environmentObject(model) }
            .onChange(of: model.pendingOpenPost) { _, p in openPending(p) }
            .onAppear { openPending(model.pendingOpenPost) }
            .onChange(of: model.feedRefreshedAt) { _, _ in openPending(model.pendingOpenPost, final: true) }
            .sheet(item: $commenting) { FeedCommentsSheet(item: $0).environmentObject(model) }
            .accessibilityIdentifier("feed-list")
            .contentMargins(.bottom, 72, for: .scrollContent)
            .background(Theme.page.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .onDisappear { if fixing == nil { model.sharingError = nil } }
            .refreshable {
                // At most one pull per 20 s (plan 3.2).
                guard Date().timeIntervalSince(lastPull) >= 20 else { return }
                lastPull = Date()
                await model.refreshFeed()
            }
            .onAppear { model.watchStart() }
            .onDisappear { model.watchStop() }
            .task {
                // First open per launch, or back after 60 s: everyone's likes too (plan 3.2).
                if model.feedRefreshedAt.map({ Date().timeIntervalSince($0) >= 60 }) ?? true { await model.refreshFeed() }
                try? await Task.sleep(for: .seconds(2))           // seen once the tab was open for 2 s
                model.markFeedSeen()
            }
        }
    }

    /// What the list shows: everything, except items first seen after `heldAfter` while the person is reading down the list.
    static func visible(_ items: [FeedItem], heldAfter: Date?, seen: [String: Date]) -> [FeedItem] {
        guard let heldAfter else { return items }
        return items.filter { i in seen[i.id].map { $0 <= heldAfter } ?? false }
    }

    /// A tap on a notification can cold-start the app before the Feed has its items: keep the request until the post is found,
    /// and give up after the first refresh that follows (`final`).
    private func openPending(_ p: PendingPost?, final: Bool = false) {
        guard let p else { return }
        showingActivity = false
        if let item = model.feedItems.first(where: { $0.streakID == p.streak && $0.id == p.item }) {
            model.pendingOpenPost = nil
            commenting = item
        } else if final {
            model.pendingOpenPost = nil
        }
    }

    private var pills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                pill(tr("All"), selected: filter == nil) { filter = nil }
                ForEach(streaks) { s in pill("\(s.goal.emoji) \(s.goal.name)", selected: filter == s.id) { filter = s.id } }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(selected ? Theme.accent.opacity(0.18) : Theme.row))
                .foregroundStyle(Theme.text)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func empty(_ title: String, _ text: String) -> some View {
        CampfireCard {
            VStack(spacing: Theme.Space.s) {
                FlameImage(state: .normal, size: 48)
                Text(verbatim: title).font(.headline).foregroundStyle(Theme.text)
                Text(verbatim: text).font(.subheadline).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed-empty")
    }

    private func days(_ items: [FeedItem]) -> [(day: LocalDay, items: [FeedItem])] {
        let today = model.todayKey
        var order: [LocalDay] = []
        var byDay: [LocalDay: [FeedItem]] = [:]
        for i in items {
            let d = min(i.day, today)                            // a day ahead of mine shows under Today
            if byDay[d] == nil { order.append(d) }
            byDay[d, default: []].append(i)
        }
        return order.map { ($0, byDay[$0]!) }
    }

    private func header(_ day: LocalDay) -> String {
        let today = model.todayKey
        if day == today { return tr("Today") }
        if day == today.adding(-1) { return tr("Yesterday") }
        return DateText.shortDay(day)
    }
}

/// One item. The whole card is one accessibility element with a full sentence.
struct FeedCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var model: AppModel
    let item: FeedItem
    @State private var showLikes = false
    @State private var showComments = false
    @State private var tip: String?
    @State private var reportingPhoto = false
    @State private var reportingNote = false
    @State private var confirmHide = false
    @State private var openingPhoto = false

    private var streak: SharedStreak? { model.sharedStreak(item.streakID) }
    private var time: String? { FeedText.time(item, seen: model.data.feedFirstSeen) }
    private var highlight: Bool { item.kind != .checkin && item.kind != .joined }

    var body: some View {
        // Milestones and bests get the campfire tint and a flame, so they stand out from plain check-ins.
        CampfireCard(tint: highlight ? Theme.warn.opacity(0.14) : nil) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                if item.userID != nil || item.isMe {
                    PersonAvatar(avatar: item.isMe ? model.myAvatar : model.avatar(user: item.userID), name: item.name,
                                 seed: item.userID ?? "", size: 40)
                } else {
                    Text(verbatim: String(item.name.prefix(1)).uppercased())
                        .font(.headline).foregroundStyle(Theme.text)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)        // a decoration: keep the letter inside its 40 pt circle
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(highlight ? Theme.warn.opacity(0.2) : Theme.row))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: FeedText.title(item)).font(highlight ? .headline : .subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    if let sub = FeedText.detail(item) {
                        Text(verbatim: sub).font(.subheadline).foregroundStyle(highlight ? Theme.warn : Theme.textSecondary)
                    }
                    if let s = streak {
                        Text(verbatim: "\(s.goal.emoji) \(s.goal.name)").font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    if let time { Text(verbatim: time).font(.caption2).foregroundStyle(Theme.textSecondary).accessibilityIdentifier("feed-time") }
                }
                Spacer(minLength: 0)
                if highlight { FlameImage(state: .done, size: 36).accessibilityHidden(true) }
                if let photo = item.photo, photo.showsImage {
                    PhotoThumb(streakID: item.streakID, photo: photo, size: 56, blurred: !item.isMe)
                }
                FeedMoreMenu(item: item, reportingPhoto: $reportingPhoto, reportingNote: $reportingNote, confirmHide: $confirmHide)
            }
            // One element with the full sentence, and the heart as its own button (finding 19).
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: FeedText.sentence(item, streak: streak?.goal.name, time: time, likes: model.likers(item).count,
                                                                 mine: model.iLike(item), pending: model.likePending(item),
                                                                 comments: model.commentCount(item))))
            .accessibilityAction(named: Text(model.iLike(item) ? tr("Unlike") : tr("Like"))) { if model.canLike(item) { model.toggleLike(item) } }
            .accessibilityAction(named: Text(tr("Who liked it"))) { showLikes = true }
            .modifier(CardPhotoActions(item: item, opening: $openingPhoto, reportingPhoto: $reportingPhoto,
                                       reportingNote: $reportingNote, confirmHide: $confirmHide))
            .accessibilityIdentifier("feed-item")
            if let photo = item.photo, let note = photo.caption { CaptionView(item: item, photo: photo, text: note) }
            likeRow
            }
        }
        .sheet(isPresented: $showLikes) { FeedLikesSheet(item: item).environmentObject(model) }
        .sheet(isPresented: $openingPhoto) { if let photo = item.photo { PhotoViewer(streakID: item.streakID, photo: photo).environmentObject(model) } }
        .sheet(isPresented: $showComments) { FeedCommentsSheet(item: item).environmentObject(model) }
    }

    /// The comment button (44 pt) with its count; opens the item sheet.
    private var commentButton: some View {
        let n = model.commentCount(item)
        return Button { showComments = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "bubble.left").font(.title3)
                if n > 0 { Text(verbatim: "\(n)").font(.subheadline.monospacedDigit()) }
            }
            .foregroundStyle(Theme.textSecondary)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tr("Comments")))
        .accessibilityValue(Text(verbatim: FeedText.comments(n)))
        .accessibilityIdentifier("feed-comment-button")
    }

    /// The heart (44 pt), the count (opens who liked it) and "Not sent yet" while a like waits to go out.
    private var likeRow: some View {
        let count = model.likers(item).count, mine = model.iLike(item)
        return HStack(spacing: Theme.Space.s) {
            Button { if let why = model.socialBlock(item) { tip = why } else { model.toggleLike(item) } } label: {
                Image(systemName: mine ? "heart.fill" : "heart").font(.title3)
                    .symbolEffect(.bounce, value: reduceMotion ? false : mine)
                    .foregroundStyle(mine ? Theme.warn : Theme.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressEffectStyle())
            .sensoryFeedback(.selection, trigger: mine)
            .accessibilityLabel(Text(mine ? tr("Unlike") : tr("Like")))
            .accessibilityValue(Text(verbatim: FeedText.likes(count)))
            .accessibilityIdentifier("feed-like")
            if count > 0 {                                          // no "0 likes": nothing to show yet
                Button { showLikes = true } label: {
                    Text(verbatim: FeedText.likes(count)).font(.subheadline.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("feed-like-count")
            }
            if model.likePending(item) {
                Label(tr("Not sent yet"), systemImage: "clock").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            if let tip { Text(verbatim: tip).font(.caption).foregroundStyle(Theme.textSecondary).onTapGesture { self.tip = nil } }
            Spacer()
            commentButton
        }
    }
}

/// Who liked one item.
struct FeedLikesSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: FeedItem

    var body: some View {
        NavigationStack {
            List {
                let names = model.likerNames(item), users = model.likers(item)
                if names.isEmpty { Text(tr("No likes yet")).foregroundStyle(Theme.textSecondary) }
                ForEach(Array(zip(users, names)), id: \.0) { user, name in
                    HStack(spacing: 10) {
                        PersonAvatar(avatar: model.avatar(user: user), name: name, seed: user, size: 32)
                        Text(verbatim: name).foregroundStyle(Theme.text)
                    }
                }
            }
            .campfireScreen()
            .navigationTitle(tr("Likes"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

enum FeedText {
    static func title(_ i: FeedItem) -> String {
        switch i.kind {
        case .checkin, .personal: return tr("\(i.name) checked in")
        case .milestone: return i.name
        case .best: return tr("\(i.name) has a new best")
        case .togetherMilestone: return i.name
        case .togetherBest: return tr("New best together")
        case .joined: return tr("\(i.name) joined")
        }
    }

    static func detail(_ i: FeedItem) -> String? {
        switch i.kind {
        case .milestone: return streakPhrase(i.n, i.unit)
        case .best: return bestPhrase(i.n, i.unit)
        case .togetherMilestone, .togetherBest: return togetherPhrase(i.n, i.unit)
        case .checkin, .joined, .personal: return nil
        }
    }

    /// The check-in note for VoiceOver (a note that the word list hides is not read out).
    static func note(_ i: FeedItem) -> String? {
        guard let text = i.photo?.caption, i.isMe || !CommentFilter.blocks(text) else { return nil }
        return text
    }

    static func likes(_ n: Int) -> String { n == 1 ? tr("1 like") : tr("\(n) likes") }
    /// "5 min. ago" in the app language.
    static func ago(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = L10n.current.locale
        f.unitsStyle = .abbreviated
        return f.localizedString(for: min(date, Date()), relativeTo: Date())
    }
    static func comments(_ n: Int) -> String { n == 1 ? tr("1 comment") : tr("\(n) comments") }

    /// "9:41 AM" under a post: the item's own time, else when this phone first saw it; nil when neither is known.
    static func time(_ i: FeedItem, seen: [String: Date], language: AppLanguage = L10n.current, timeZone: TimeZone = .current) -> String? {
        let t = FeedBuilder.postTime(i, seen)
        return t == .distantPast ? nil : DateText.shortTime(t, language: language, timeZone: timeZone)
    }

    static func sentence(_ i: FeedItem, streak: String?, time: String? = nil, likes n: Int = 0, mine: Bool = false, pending: Bool = false, comments: Int = 0) -> String {
        [title(i), detail(i), streak, time, i.photo?.showsImage == true ? tr("Photo") : nil, note(i), n > 0 ? likes(n) : nil, mine ? tr("You liked it") : nil, comments > 0 ? Self.comments(comments) : nil,
         pending ? tr("Not sent yet") : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

private struct FeedTopKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// VoiceOver: the card is one element, so the photo and the ··· menu get their own actions (App Review 1.2: report on every post).
struct CardPhotoActions: ViewModifier {
    let item: FeedItem
    @Binding var opening: Bool
    @Binding var reportingPhoto: Bool
    @Binding var reportingNote: Bool
    @Binding var confirmHide: Bool

    func body(content: Content) -> some View {
        let hasPhoto = item.photo?.showsImage == true
        let others = FeedMoreMenu.applies(item)
        content.accessibilityActions {
            if hasPhoto { Button(tr("Open photo")) { opening = true } }
            if others, hasPhoto { Button(tr("Report photo")) { reportingPhoto = true } }
            if others, item.photo?.caption != nil { Button(tr("Report note")) { reportingNote = true } }
            if others { Button(tr("Hide \(item.name)")) { confirmHide = true } }
        }
    }
}
