import SwiftUI

/// Places Today can push (groups live here now that there is no Groups tab). Habits push their plain ID.
enum TodayRoute: Hashable {
    case shared(UUID)
    /// The editors are in the same path as everything else. As `isPresented` destinations they raced the group page
    /// that a new group pushes (Save closes the editor while the path changes), which left a blank page.
    case newHabit
    case newGroup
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
    /// Personal | Groups (empty until the person picks; then the default follows `TodayViewModel.defaultMode`).
    @AppStorage("todayMode") private var modeRaw = ""
    @State private var showingNewGroup = false

    private var mode: TodayViewModel.Mode {
        if let m = TodayViewModel.Mode(rawValue: modeRaw) { return m }
        let all = TodayViewModel(model)
        return TodayViewModel.defaultMode(hasPersonal: all.hasPersonalHabits, hasGroups: all.hasGroups)
    }
    private var vm: TodayViewModel { TodayViewModel(model, mode: mode) }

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
            .navigationDestination(for: TodayRoute.self) { route in
                switch route {
                case .shared(let id): SharedStreakDetailView(streakID: id)
                case .newHabit: HabitEditor(habit: nil)
                case .newGroup: HabitEditor(habit: nil, startShared: true)
                }
            }
            // An accepted invitation (also on a cold launch) opens its group here.
            .onAppear(perform: openPendingShared)
            .task(id: modeRaw) { if mode == .groups { await model.syncOnOpen() } }       // the Groups list shows the friends' newest check-ins
            .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
                // Groups: each minute, so a card's status turns red inside the last hours without a reopen.
                // Each minute also looks for a phone-check violation the Screen Time extension wrote while the app was open.
                lastHour = vm.hour; clockTick += 1
            }
            .onChange(of: scenePhase) { _, p in if p == .active { clockTick += 1 } }
            .onChange(of: model.openSharedID) { _, _ in openPendingShared() }
            // The buttons (and the empty states' bindings) only ask; the path does the push.
            .onChange(of: showingNew) { _, on in if on { showingNew = false; path.append(TodayRoute.newHabit) } }
            .onChange(of: showingNewGroup) { _, on in if on { showingNewGroup = false; path.append(TodayRoute.newGroup) } }
            // A new personal habit made while Groups is showing: show Personal, where it is.
            .onChange(of: model.openHabitID) { _, id in
                guard id != nil else { return }
                model.openHabitID = nil
                modeRaw = TodayViewModel.Mode.personal.rawValue
            }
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
        return HeroScene(hour: vm.hour, allDone: c.habits > 0 && c.toGo == 0, lit: vm.fireLit, hasHero: value != nil || vm.fireLit || vm.dyingToken != nil, habitID: heroHabit,
                         value: value?.0 ?? 0, unit: value?.1 ?? .day, heroDone: value?.2 ?? false, reduceMotion: reduceMotion,
                         dyingToken: vm.dyingToken, onDying: { if let t = vm.dyingToken { model.markFireShown(t) } })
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
                if mode == .groups && !vm.groupCards.isEmpty {
                    let groups = vm.groupCards
                    GroupsHeroView(subtitle: TodayViewModel.groupsSubtitle(count: groups.count, anyWeekly: groups.contains(where: \.weekly)))
                        .padding(.horizontal, 20)
                } else {
                    HeroStreakView(hero: vm.hero, reduceMotion: reduceMotion)
                        .padding(.horizontal, 16)
                }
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
                if !vm.hasNoHabits && mode == .personal { Text(verbatim: countsText).font(.callout).foregroundStyle(Color("WarmBrown")) }
            }
            Picker(tr("Show"), selection: Binding(get: { mode }, set: { modeRaw = $0.rawValue })) {
                Text(tr("Personal")).tag(TodayViewModel.Mode.personal)
                Text(tr("Groups")).tag(TodayViewModel.Mode.groups)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("today-mode")
            needsBanner                                             // what needs me shows in both positions
            if vm.hasNoHabits {
                if mode == .groups { EmptyGroupsView(showingNewGroup: $showingNewGroup) }
                else { EmptyTodayView(showingNew: $showingNew, hasGroups: vm.hasGroups) }
            } else if mode == .groups {
                // One calm card per group (Christine's mockup); the check-in stays on the card only while it is mine to do.
                ForEach(vm.groupCards) { g in GroupCardView(group: g) }
                newGroupButton
                otherGroupsSection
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

    /// Groups without a card above (no habit linked here, a request waiting, an answer, or ended): one plain row each, so
    /// every group stays one tap away (the old Settings > Shared streaks list is gone).
    @ViewBuilder private var otherGroupsSection: some View {
        let others = vm.otherGroups
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(tr("Other groups")).font(.subheadline.weight(.semibold)).foregroundStyle(Color("WarmSecondary"))
                    .accessibilityAddTraits(.isHeader)
                ForEach(others) { g in
                    NavigationLink(value: TodayRoute.shared(g.id)) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: g.title).font(.headline).foregroundStyle(Color("WarmBrown"))
                                Text(verbatim: g.note).font(.caption).foregroundStyle(Color("WarmSecondary"))
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color("WarmSecondary"))
                                .accessibilityHidden(true)
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Color("WarmGreen").opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("other-group")
                }
            }
            .padding(.top, 8)
        }
    }

    private var newGroupButton: some View {
        Button { showingNewGroup = true } label: {
            Label(tr("Create group"), systemImage: "plus").font(.headline).foregroundStyle(Color("WarmGreenText"))
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(Color("WarmGreen").opacity(0.22)))
                .overlay(Capsule().stroke(Color("WarmGreen").opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
        .accessibilityIdentifier("new-group-streak")
    }

    /// A shared streak I just joined (also on a cold launch, a push or a new group) opens here, under Groups.
    private func openPendingShared() {
        guard let id = model.openSharedID else { return }
        model.openSharedID = nil
        guard model.sharedStreak(id) != nil else { return }
        modeRaw = TodayViewModel.Mode.groups.rawValue
        if path.isEmpty { path.append(TodayRoute.shared(id)); return }
        // A page is open (the editor that just made this group): go back first, then push. Doing both in one update
        // showed the group page blank (only its toolbar). shortcut: a fixed wait for the pop animation; use a
        // completion-based pop if SwiftUI gets one.
        path = NavigationPath()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            if path.isEmpty, model.sharedStreak(id) != nil { path.append(TodayRoute.shared(id)) }
        }
    }

    /// One compact line for everything that needs the person (see `TodayViewModel.needsYou`). Nothing when nothing does.
    @ViewBuilder private var needsBanner: some View {
        if let n = vm.needsYou {
            Button {
                modeRaw = TodayViewModel.Mode.groups.rawValue
                // Several need me: the Groups list shows each of them (cards, then "Other groups").
                if let id = n.streakID { path.append(TodayRoute.shared(id)) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.2.fill").foregroundStyle(Color("WarmBrown")).accessibilityHidden(true)
                    Text(verbatim: n.text).font(.subheadline.weight(.semibold)).foregroundStyle(Color("WarmBrown"))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color("WarmSecondary"))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Color("FlameOrange").opacity(0.18)))
            }
            .buttonStyle(PressEffectStyle())
            .accessibilityLabel(Text(verbatim: n.text))
            .accessibilityHint(Text(tr("Opens it")))
            .accessibilityIdentifier("needs-you")
        }
    }
}

/// The no-habits state: a gentle nudge to start.
struct EmptyTodayView: View {
    @Binding var showingNew: Bool
    var hasGroups = false
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 16) {
            Text(tr("Start your first streak")).font(.title2.bold()).multilineTextAlignment(.center)
            Text(tr("Pick one thing you want to do consistently.")).foregroundStyle(Color("WarmSecondary")).multilineTextAlignment(.center)
            Button(tr("Add a Habit")) { showingNew = true }.buttonStyle(.borderedProminent).tint(Color("WarmGreenText"))
            Text(hasGroups ? tr("Your group habits are under Groups.") : tr("To do a habit with friends, start a group streak under Groups.")).font(.subheadline)
                .foregroundStyle(Color("WarmSecondary")).multilineTextAlignment(.center)
                .accessibilityIdentifier("empty-invite-line")
            // Joining needs no habit first: paste an invite here.
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                Task { @MainActor in await model.openPastedInvite(text) }
            }
            .accessibilityIdentifier("empty-paste-invite")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

/// Groups with nothing yet: start a group streak, or join one with an invite.
struct EmptyGroupsView: View {
    @Binding var showingNewGroup: Bool
    @EnvironmentObject private var model: AppModel
    var body: some View {
        VStack(spacing: 16) {
            Text(tr("No group streaks yet")).font(.title2.bold()).multilineTextAlignment(.center)
            Text(tr("Do a habit together with friends. Each of you checks in on your own phone.")).foregroundStyle(Color("WarmSecondary"))
                .multilineTextAlignment(.center)
            Button(tr("New group streak")) { showingNewGroup = true }.buttonStyle(.borderedProminent).tint(Color("WarmGreenText"))
                .accessibilityIdentifier("new-group-streak")
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                Task { @MainActor in await model.openPastedInvite(text) }
            }
            .accessibilityIdentifier("groups-paste-invite")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}
