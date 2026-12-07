import SwiftUI

/// Places Today can push (groups live here now that there is no Groups tab). Habits push their plain ID.
enum TodayRoute: Hashable {
    case shared(UUID)
    case allShared
    case newShared
}

/// The default screen, "campfire" style: a pixel scene header with the greeting, the date and the hero streak by the
/// fire; then a cream sheet with today's habits; then the family rows. No leaderboard. All streak maths come from the
/// model through `TodayViewModel`; this file only lays things out.
struct TodayView: View {
    @EnvironmentObject private var model: AppModel
    @State private var path = NavigationPath()
    @State private var showingNew = false
    @State private var showNotDue = false
    @State private var showingCalendar = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    /// Bumped every minute and when the app returns, so the time-of-day scene follows the clock.
    @State private var clockTick = 0
    @State private var lastHour = -1

    private var vm: TodayViewModel { TodayViewModel(model) }

    var body: some View {
        NavigationStack(path: $path) {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        header(top: geo.safeAreaInsets.top, height: max(290, geo.size.height * 0.36) + geo.safeAreaInsets.top)
                        VStack(spacing: 14) {
                            sheet
                            let saves = vm.savesRow
                            SavesRowView(available: saves.available, cap: saves.cap)
                            sharedSection
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, -30)
                    }
                }
                .ignoresSafeArea(edges: .top)
                // Let the content clear the floating tab bar: the bottom inset the system reports, not a hard-coded pad.
                .contentMargins(.bottom, geo.safeAreaInsets.bottom + 12, for: .scrollContent)
            }
            .background(Color("PageBackground").ignoresSafeArea())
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
            .overlay(alignment: .bottom) { SharedCompletionBanner() }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Habit.ID.self) { HabitDetailView(habitID: $0) }
            .navigationDestination(isPresented: $showingNew) { HabitEditor(habit: nil) }
            .navigationDestination(for: TodayRoute.self) { route in
                switch route {
                case .shared(let id): SharedStreakDetailView(streakID: id)
                case .allShared: SharedStreaksListView()
                case .newShared: HabitEditor(habit: nil, shared: true)
                }
            }
            // An accepted invitation (also on a cold launch) opens its group here.
            .onAppear(perform: openPendingShared)
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in if vm.hour != lastHour { lastHour = vm.hour; clockTick += 1 } }
            .onChange(of: scenePhase) { _, p in if p == .active { clockTick += 1 } }
            .onChange(of: model.openSharedID) { _, _ in openPendingShared() }
            .sheet(isPresented: $showingCalendar) {
                NavigationStack {
                    HistoryMonthView()
                        .navigationTitle(tr("History"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { showingCalendar = false } } }
                }
                .environmentObject(model)
            }
        }
    }

    // MARK: Header

    private var heroScene: some View {
        let _ = clockTick                      // re-read the clock each minute
        let c = vm.todayCounts
        var value: (Int, TodayViewModel.Unit, Bool)?
        var heroHabit: UUID?
        if case .streak(let hid, _, _, let v, let u, _, let f) = vm.hero { value = (v, u, f == .done); heroHabit = hid }
        return HeroScene(hour: vm.hour, allDone: c.habits > 0 && c.toGo == 0, lit: c.habits > c.toGo, hasHero: value != nil, habitID: heroHabit,
                         value: value?.0 ?? 0, unit: value?.1 ?? .day, heroDone: value?.2 ?? false, reduceMotion: reduceMotion)
    }

    private func header(top: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            heroScene
            // The grass fades into the page, so the sheet sits on a soft edge.
            LinearGradient(colors: [.clear, Color("PageBackground")], startPoint: .init(x: 0.5, y: 0.82), endPoint: .bottom)
            VStack(alignment: .leading, spacing: 12) {
                CampfireHeader(title: vm.greeting,
                               subtitle: model.todayNow.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)),
                               onScene: true) {
                    headerButton("calendar", label: tr("History"), dot: model.hasPendingMissedDay) { showingCalendar = true }
                    headerButton("plus", label: tr("New habit"), dot: false) { showingNew = true }
                }
                Spacer(minLength: 0)
                HeroStreakView(hero: vm.hero, reduceMotion: reduceMotion)
                    .padding(.horizontal, 16)
            }
            .padding(.top, top)
            .padding(.bottom, 40)
        }
        .frame(height: height)
        .clipped()
    }

    private func headerButton(_ symbol: String, label: String, dot: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(Color("WarmBrown"))
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(Color("Cream").opacity(0.92)))
                .overlay(alignment: .topTrailing) {
                    if dot { Circle().fill(.red).frame(width: 11, height: 11).offset(x: 3, y: -3) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(dot ? tr("A missed day is waiting") : "")
    }

    // MARK: The cream sheet

    private var countsText: String {
        let c = vm.todayCounts
        if c.habits > 0 && c.toGo == 0 { return tr("All done today") }
        return "\(tr("\(c.habits) habits")) · \(tr("\(c.toGo) to go"))"
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(tr("Today")).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if !vm.hasNoHabits { Text(verbatim: countsText).font(.callout).foregroundStyle(Color("WarmBrown")) }
            }
            if vm.hasNoHabits {
                EmptyTodayView(showingNew: $showingNew)
            } else {
                ForEach(vm.dueCards) { card in TodayHabitCard(card: card, reduceMotion: reduceMotion) }
                let notDue = vm.notDueCards
                if !notDue.isEmpty { notDueSection(notDue) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.sheet).fill(Color("Cream")))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
    }

    @ViewBuilder private func notDueSection(_ cards: [TodayViewModel.HabitCard]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation { showNotDue.toggle() } } label: {
                HStack {
                    Text(tr("Not due today")).font(.subheadline.weight(.semibold)).foregroundStyle(Color("WarmSecondary"))
                    Image(systemName: showNotDue ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(Color("WarmSecondary"))
                    Spacer()
                }
            }
            .accessibilityLabel(tr("Not due today, \(cards.count) habits"))
            if showNotDue {
                ForEach(cards) { card in TodayHabitCard(card: card, reduceMotion: reduceMotion) }
            }
        }
        .padding(.top, 4)
    }

    /// A shared streak I just joined (also on a cold launch) opens here.
    private func openPendingShared() {
        guard let id = model.openSharedID else { return }
        model.openSharedID = nil
        guard model.sharedStreak(id) != nil else { return }
        path = NavigationPath()
        path.append(TodayRoute.shared(id))
    }

    // MARK: Shared streaks

    /// SHARED STREAKS: one card per shared streak (3, then "See all"). Below the personal hero and today's habits.
    @ViewBuilder private var sharedSection: some View {
        let cards = vm.sharedCards
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tr("Shared Streaks")).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { path.append(TodayRoute.newShared) } label: {
                    Image(systemName: "plus").font(.body.weight(.semibold)).foregroundStyle(Theme.text)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Theme.row))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("New shared streak"))
            }
            if cards.isEmpty && vm.hasMoreShared {
                // Everything shared is already on a habit card: only the + and "See all" stay.
                Button(tr("See all shared streaks")) { path.append(TodayRoute.allShared) }
                    .font(.callout.weight(.semibold)).tint(Theme.accent)
            } else if cards.isEmpty {
                Button { path.append(TodayRoute.newShared) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Do it together")).font(.headline).foregroundStyle(Theme.text)
                        Text(tr("Invite a friend to a habit. You each keep your own streak.")).font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Theme.row))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shared-empty")
            } else {
                ForEach(cards.prefix(3)) { card in
                    Button { path.append(TodayRoute.shared(card.id)) } label: {
                        SharedStreakCardView(card: card, myHabitMissing: model.sharedStreak(card.id).map(model.isMyHabitMissing) ?? false)
                    }
                        .buttonStyle(.plain)
                }
                if cards.count > 3 || vm.hasEndedShared || vm.hasMoreShared {
                    Button(tr("See all shared streaks")) { path.append(TodayRoute.allShared) }
                        .font(.callout.weight(.semibold)).tint(Theme.accent)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.sheet).fill(Theme.card))
    }
}

/// The no-habits state: a gentle nudge to start.
struct EmptyTodayView: View {
    @Binding var showingNew: Bool
    var body: some View {
        VStack(spacing: 16) {
            Text(tr("Start your first streak")).font(.title2.bold()).multilineTextAlignment(.center)
            Text(tr("Pick one thing you want to do consistently.")).foregroundStyle(Color("WarmSecondary")).multilineTextAlignment(.center)
            Button(tr("Add a Habit")) { showingNew = true }.buttonStyle(.borderedProminent).tint(Color("WarmGreenText"))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}
