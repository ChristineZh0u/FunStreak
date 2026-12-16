import SwiftUI

@main
struct FunStreakApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = FunStreakApp.makeModel()

    init() {
        NotifySwitches.migrate()                                  // the old "Likes and comments" switch becomes Likes + Comments
        // A UI-test seed starts with the Today switch at its default, unless the test passes -todayMode.
        if UITestSeed.active && !ProcessInfo.processInfo.arguments.contains("-todayMode") {
            UserDefaults.standard.removeObject(forKey: "todayMode")
        }
        // Navigation titles in the campfire text color on every screen (SwiftUI has no title color of its own).
        let text = UIColor(named: "WarmBrown") ?? .label
        UINavigationBar.appearance().largeTitleTextAttributes = [.foregroundColor: text]
        UINavigationBar.appearance().titleTextAttributes = [.foregroundColor: text]
    }

    /// A UI-test seed uses an in-memory repository; otherwise the normal on-disk one.
    private static func makeModel() -> AppModel {
        if let repo = UITestSeed.repositoryIfRequested() {
            // The Feed seed gets a local fake public database, so a like can be tapped (it stays "Not sent yet").
            #if DEBUG
            if let mode = DebugJoinDemo.mode { return DebugJoinDemo.makeModel(repo: repo, mode: mode) }
            if DebugFriendDemo.active { return DebugFriendDemo.makeModel(repo: repo) }
            if ProcessInfo.processInfo.arguments.contains("demo") {
                let m = AppModel(repository: repo, backend: nil, publicStore: InMemoryPublicDB().store(for: "_me"), keyStore: InMemoryKeyStore())
                DemoSeed.addSocial(m)
                // Screenshots of Share a Moment: the post sheet for the sleep habit (in two groups) opens at launch.
                if ProcessInfo.processInfo.arguments.contains("-openShare"),
                   let s = m.data.sharedStreaks.first(where: { $0.goal.name == "Bed by 11" }) { m.postPrompt = PostPrompt(id: s.id) }
                return m
            }
            #endif
            if ProcessInfo.processInfo.arguments.contains("feed") || ProcessInfo.processInfo.arguments.contains("activity") {
                let m = AppModel(repository: repo, backend: nil, publicStore: InMemoryPublicDB().store(for: "_me"), keyStore: InMemoryKeyStore())
                if ProcessInfo.processInfo.arguments.contains("activity"), let s = m.data.sharedStreaks.first {
                    // Sam's comment on my check-in, as if it had been synced (comments live in memory, not in the data file).
                    let day = m.todayKey.adding(-1)
                    let key = FeedKey.make(s.id, .checkin, user: "_me", stint: 0, day: day, n: 0, unit: .day)
                    m.publicSync?.commentCache[s.id] = ["_sam": ["c1": FeedComment(item: key, text: "Well done, keep going!",
                                                                                   at: Date().addingTimeInterval(-1800), itemDay: day)]]
                }
                return m
            }
            return AppModel(repository: repo, backend: nil)
        }
        return AppModel(backend: AppBackend.make(), publicStore: AppBackend.makePublic())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
    }
}

struct RootView: View {
    @AppStorage(L10n.storageKey) private var languageRaw = AppLanguage.system.rawValue
    @AppStorage("selectedTab") private var tab = 0
    @AppStorage(LanguageChoice.flagKey) private var languageChosen = false
    @State private var languagePicked = false
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var model: AppModel
    /// The missed-day rows for this open; non-empty means the "did you forget?" sheet is showing.
    @State private var missed: [AppModel.MissedPrompt] = []
    /// "No" to the groups question hides it until the app starts again (a new process).
    @State private var migrationDeclined = false
    /// After Yes, the sheet stays open to show the result and the copy.
    @State private var migrationShowingResult = false

    var body: some View {
        // Three tabs: Today, Feed (1.1) and Settings. History is reached from Today (calendar button).
        TabView(selection: $tab) {
            TodayView()
                .tabItem { Label(tr("Today"), systemImage: "house.fill") }
                .tag(0)
            FeedView()
                .tabItem { Label(tr("Feed"), systemImage: "bubble.left.and.bubble.right") }
                .badge(model.feedNewCount)
                .tag(1)
            SettingsView()
                .tabItem { Label(tr("Settings"), systemImage: "gearshape") }
                .tag(2)
        }
        .tint(Color("WarmGreenText"))
        // A new id rebuilds the screens so every string is read again in the new language.
        .id(languageRaw)
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await model.onBecameActive(); showMissedIfAny() } } }
        .task { await model.onBecameActive(); showMissedIfAny() }
        .onAppear { if ![0, 1, 2].contains(tab) { tab = 0 } }   // an old Groups / History tab choice
        .sheet(item: $model.pendingPublicJoin, onDismiss: { model.presentPendingNotifyPrompt() }) { p in PublicJoinSheet(pending: p).environmentObject(model) }
        .alert(tr("Could not join"), isPresented: Binding(get: { model.joinError != nil && model.pendingPublicJoin == nil }, set: { if !$0 { model.joinError = nil } })) {
            Button(tr("Send report")) { model.joinError = nil; model.showDebugReport = true }
            Button(tr("OK"), role: .cancel) { model.joinError = nil }
        } message: { Text(verbatim: model.joinError ?? "") }
        .alert(tr("Phone already used past the limit tonight"),
               isPresented: Binding(get: { model.sleepTapWarning != nil }, set: { if !$0 { model.sleepTapWarning = nil } })) {
            Button(tr("Tap anyway")) {
                if let h = model.sleepTapWarning { model.toggleToday(habit: h, confirmed: true) }
                model.sleepTapWarning = nil
            }
            Button(tr("Cancel"), role: .cancel) { model.sleepTapWarning = nil }
        } message: { Text(tr("So tonight won't count. You can still tap Going to bed.")) }

        .sheet(isPresented: Binding(get: { model.showDebugReport && model.pendingPublicJoin == nil }, set: { model.showDebugReport = $0 })) {
            DebugReportSheet().environmentObject(model)
        }
        .sheet(isPresented: Binding(get: { migrationShowingResult
                                        || (model.needsGroupsMigrationAnswer && !migrationDeclined && model.pendingPublicJoin == nil) },
                                    set: { if !$0 { if !migrationShowingResult { migrationDeclined = true }; migrationShowingResult = false } })) {
            GroupsMigrationSheet(declined: $migrationDeclined, showingResult: $migrationShowingResult).environmentObject(model)
        }
        .sheet(isPresented: Binding(get: { !missed.isEmpty }, set: { if !$0 { missed = [] } })) {
            MissedDaySheet(prompts: missed).environmentObject(model)
        }
        .onReceive(ShareLinkInbox.shared.$url.compactMap { $0 }) { url in
            // A tapped invitation (iOS already asked "Join?"): accept it, then show the Groups tab.
            ShareLinkInbox.shared.url = nil
            tab = 0                                   // Today opens the group once it is accepted
            // A funstreak://join link (Plan B, D2) opens the invite. Any other funstreak:// URL is ignored (another app may
            // claim the scheme, code review #20). Only an iCloud share link gets the "older version" message.
            if let link = JoinLink.parse(url) { Task { await model.openJoinLink(link) } }
            else if url.scheme == "https", url.host?.hasSuffix("icloud.com") == true { Task { await model.acceptInvite(url: url) } }
        }
        .environment(\.locale, (AppLanguage(rawValue: languageRaw) ?? .system).locale)
        // A fresh install starts with the language choice, above everything else.
        .overlay {
            if LanguageChoice.shouldShow(chosen: languageChosen || languagePicked, hasData: !model.data.habits.isEmpty || !model.data.sharedStreaks.isEmpty,
                                         forced: LanguageChoice.forced && !languagePicked, seeded: LanguageChoice.seeded) {
                LanguageChoiceView { lang in
                    languageRaw = lang.rawValue                  // the same setting as Settings > Language
                    languageChosen = true
                    languagePicked = true
                }
                .transition(.opacity)
            }
        }
        .task {
            // Someone who already has data never sees it, and never will (even after deleting everything).
            if !languageChosen, !model.data.habits.isEmpty || !model.data.sharedStreaks.isEmpty { languageChosen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .publicStreakPush)) { note in
            Task {
                await model.refreshForPush(subscription: note.userInfo?["sid"] as? String)   // that group first, then the rest
                (note.object as? OnceCompletion)?.finish(.newData)
            }
        }
        // Midnight and time-zone changes: "today" moves, so the screens redraw (review 1.6).
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in model.objectWillChange.send() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in model.objectWillChange.send() }
        .onReceive(NotificationCenter.default.publisher(for: .notifyTapped)) { _ in model.openFromNotification() }
        .onAppear { model.openFromNotification() }                  // a tap that launched the app
        .overlay(alignment: .top) {
            if let notice = model.serviceNotice {
                Text(verbatim: notice)
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(Capsule().fill(.thinMaterial)).padding(.top, 54)
                    .accessibilityIdentifier("service-notice")
            } else if model.saveFailed {

                Text(tr("Could not save on this iPhone. Free up space; it tries again with your next change."))
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 14).padding(.vertical, 8).background(Capsule().fill(.thinMaterial)).padding(.top, 54)
                    .accessibilityIdentifier("save-failed")
            }
        }
        .sheet(item: $model.postPrompt) { p in
            if let block = p.block { PostBlockSheet(block: block) }
            else if let habit = p.habit { PostSheet(target: .personal(habit)).environmentObject(model) }
            else { PostSheet(streakID: p.id).environmentObject(model) }
        }
        .sheet(item: $model.notifyPrompt) { NotifyPromptSheet(moment: $0).environmentObject(model) }
    }

    /// Shows the "did you forget?" sheet once per open, when some habit missed yesterday. Skips while one is open.
    private func showMissedIfAny() {
        guard missed.isEmpty else { return }
        missed = model.missedPrompts()
    }
}
