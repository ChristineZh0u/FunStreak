import SwiftUI

@main
struct FunStreakApp: App {
    #if DEBUG || M0_SPIKE
    @UIApplicationDelegateAdaptor(SpikeAppDelegate.self) private var spikeDelegate
    #endif
    @StateObject private var model = AppModel()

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
        .onChange(of: scenePhase) { _, phase in if phase == .active { model.refresh() } }
        .environment(\.locale, (AppLanguage(rawValue: languageRaw) ?? .system).locale)
    }
}
