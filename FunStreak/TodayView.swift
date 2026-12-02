import SwiftUI

/// The default screen. The CURRENT streak is the hero; then today's habits; then the family card(s).
/// No leaderboard, no game mechanics. All streak maths come from the model through `TodayViewModel`.
struct TodayView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selectedTab: Int
    @State private var showingNew = false
    @State private var showNotDue = false
    /// The bottom safe-area inset (home indicator + the floating tab bar), read from the system, not hard-coded.
    @State private var tabBarInset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var vm: TodayViewModel { TodayViewModel(model) }

    var body: some View {
        NavigationStack {
            Group {
                if vm.hasNoHabits {
                    EmptyTodayView(showingNew: $showingNew)
                } else {
                    ScrollView {
                        VStack(spacing: 20) {
                            HeroStreakView(hero: vm.hero, reduceMotion: reduceMotion)
                                .padding(.top, 8)
                            let saves = vm.savesRow
                            SavesRowView(available: saves.available, cap: saves.cap)

                            let due = vm.dueCards
                            if !due.isEmpty {
                                section(tr("TODAY")) {
                                    ForEach(due) { card in TodayHabitCard(card: card, reduceMotion: reduceMotion) }
                                }
                            }

                            let notDue = vm.notDueCards
                            if !notDue.isEmpty {
                                notDueSection(notDue)
                            }

                            familySection()
                        }
                        .padding(.horizontal)
                    }
                    // Let the scroll content clear the floating tab bar: read the bottom safe-area inset the system
                    // reports (home indicator + the floating bar) and inset the scroll content by it. No hard-coded pad.
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { tabBarInset = proxy.safeAreaInsets.bottom }
                                .onChange(of: proxy.safeAreaInsets.bottom) { _, new in tabBarInset = new }
                        }
                    )
                    .contentMargins(.bottom, tabBarInset, for: .scrollContent)
                }
            }
            .overlay(alignment: .top) {
                if model.justEarnedSave {
                    Label(tr("You earned a streak save"), systemImage: "snowflake")
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(.thinMaterial))
                        .padding(.top, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .task {
                            try? await Task.sleep(nanoseconds: 2_200_000_000)
                            withAnimation { model.justEarnedSave = false }
                        }
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.3), value: model.justEarnedSave)
            .navigationTitle(tr("Today"))
            .navigationDestination(for: Habit.ID.self) { HabitDetailView(habitID: $0) }
            .toolbar {
                Button { showingNew = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel(tr("New habit"))
            }
            .navigationDestination(isPresented: $showingNew) { HabitEditor(habit: nil) }
        }
    }

    @ViewBuilder private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func notDueSection(_ cards: [TodayViewModel.HabitCard]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation { showNotDue.toggle() } } label: {
                HStack {
                    Text(tr("Not due today")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Image(systemName: showNotDue ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .accessibilityLabel(tr("Not due today, \(cards.count) habits"))
            if showNotDue {
                ForEach(cards) { card in TodayHabitCard(card: card, reduceMotion: reduceMotion) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func familySection() -> some View {
        if vm.hasGroups {
            let cards = vm.familyCards
            VStack(spacing: 12) {
                ForEach(cards.prefix(3)) { card in FamilyStreakCard(card: card) }
                if cards.count > 3 {
                    Button(tr("See all groups")) { selectedTab = 1 }.font(.callout)
                }
            }
        } else {
            InviteFamilyCard(selectedTab: $selectedTab)
        }
    }
}

/// The no-habits state: a gentle nudge to start.
struct EmptyTodayView: View {
    @Binding var showingNew: Bool
    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: "🔥").font(.system(size: 72))
            Text(tr("Start your first streak")).font(.title2.bold()).multilineTextAlignment(.center)
            Text(tr("Pick one thing you want to do consistently.")).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(tr("Add a Habit")) { showingNew = true }.buttonStyle(.borderedProminent)
        }
        .padding()
    }
}

/// Shown when the user is in no group: invite family, no fake family.
struct InviteFamilyCard: View {
    @Binding var selectedTab: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("Streak with family")).font(.headline)
            Text(tr("Protect a streak together with people you care about.")).font(.callout).foregroundStyle(.secondary)
            Button(tr("Invite family")) { selectedTab = 1 }.font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
    }
}
