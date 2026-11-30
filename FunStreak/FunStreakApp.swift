import SwiftUI

@main
struct FunStreakApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
    }
}

struct RootView: View {
    var body: some View {
        TabView {
            HabitsView()
                .tabItem { Label("Habits", systemImage: "flame.fill") }
            GroupsView()
                .tabItem { Label("Groups", systemImage: "person.3.fill") }
        }
    }
}
