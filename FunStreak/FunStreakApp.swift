import SwiftUI

@main
struct FunStreakApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = FunStreakApp.makeModel()

    /// A UI-test seed uses an in-memory repository; otherwise the normal on-disk one.
    private static func makeModel() -> AppModel {
        if let repo = UITestSeed.repositoryIfRequested() { return AppModel(repository: repo, backend: nil) }
        return AppModel(backend: AppBackend.make())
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
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var model: AppModel
    /// The missed-day rows for this open; non-empty means the "did you forget?" sheet is showing.
    @State private var missed: [AppModel.MissedPrompt] = []

    var body: some View {
        // Tags stay 0 Today, 1 Groups, 2 Settings (links and tests use them); History is 3 but shows second.
        TabView(selection: $tab) {
            TodayView(selectedTab: $tab)
                .tabItem { Label(tr("Today"), systemImage: "house.fill") }
                .tag(0)
            HistoryView()
                .tabItem { Label(tr("History"), systemImage: "chart.bar.fill") }
                .tag(3)
            GroupsView()
                .tabItem { Label(tr("Groups"), systemImage: "person.3.fill") }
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
        .sheet(isPresented: Binding(get: { !missed.isEmpty }, set: { if !$0 { missed = [] } })) {
            MissedDaySheet(prompts: missed).environmentObject(model)
        }
        .onReceive(ShareLinkInbox.shared.$url.compactMap { $0 }) { url in
            // A tapped invitation (iOS already asked "Join?"): accept it, then show the Groups tab.
            ShareLinkInbox.shared.url = nil
            tab = 1
            Task { await model.acceptInvite(url: url) }
        }
        .environment(\.locale, (AppLanguage(rawValue: languageRaw) ?? .system).locale)
    }

    /// Shows the "did you forget?" sheet once per open, when some habit missed yesterday. Skips while one is open.
    private func showMissedIfAny() {
        guard missed.isEmpty else { return }
        missed = model.missedPrompts()
    }
}
