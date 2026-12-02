import SwiftUI

@main
struct FunStreakApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel(backend: AppBackend.make())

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
        TabView(selection: $tab) {
            HabitsView()
                .tabItem { Label(tr("Habits"), systemImage: "flame.fill") }
                .tag(0)
            GroupsView()
                .tabItem { Label(tr("Groups"), systemImage: "person.3.fill") }
                .tag(1)
            SettingsView()
                .tabItem { Label(tr("Settings"), systemImage: "gearshape.fill") }
                .tag(2)
        }
        // A new id rebuilds the screens so every string is read again in the new language.
        .id(languageRaw)
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await model.onBecameActive(); showMissedIfAny() } } }
        .task { await model.onBecameActive(); showMissedIfAny() }
        .sheet(isPresented: Binding(get: { !missed.isEmpty }, set: { if !$0 { missed = [] } })) {
            MissedDaySheet(prompts: missed).environmentObject(model)
        }
        .onReceive(ShareLinkInbox.shared.$url.compactMap { $0 }) { url in
            // A tapped invite link: ask to join, then show the Groups tab.
            ShareLinkInbox.shared.url = nil
            tab = 1
            Task { await model.joinGroup(url: url) }
        }
        .environment(\.locale, (AppLanguage(rawValue: languageRaw) ?? .system).locale)
    }

    /// Shows the "did you forget?" sheet once per open, when some habit missed yesterday. Skips while one is open.
    private func showMissedIfAny() {
        guard missed.isEmpty else { return }
        missed = model.missedPrompts()
    }
}
