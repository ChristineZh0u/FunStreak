import SwiftUI

/// The default screen, "campfire" style: a pixel scene header with the greeting, the date and the hero streak by the
/// fire; then a cream sheet with today's habits; then the family rows. No leaderboard. All streak maths come from the
/// model through `TodayViewModel`; this file only lays things out.
struct TodayView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selectedTab: Int
    @State private var showingNew = false
    @State private var showNotDue = false
    @State private var showingCalendar = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale

    private var vm: TodayViewModel { TodayViewModel(model) }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 0) {
                        header(top: geo.safeAreaInsets.top, height: max(290, geo.size.height * 0.36) + geo.safeAreaInsets.top)
                        VStack(spacing: 14) {
                            sheet
                            let saves = vm.savesRow
                            SavesRowView(available: saves.available, cap: saves.cap)
                            familySection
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
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Habit.ID.self) { HabitDetailView(habitID: $0) }
            .navigationDestination(isPresented: $showingNew) { HabitEditor(habit: nil) }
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

    private func header(top: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            CampfireScene(hour: vm.hour)
            // The grass fades into the page, so the sheet sits on a soft edge.
            LinearGradient(colors: [.clear, Color("PageBackground")], startPoint: .init(x: 0.5, y: 0.82), endPoint: .bottom)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: vm.greeting).font(.title2.weight(.bold)).foregroundStyle(.white)
                            .lineLimit(2).minimumScaleFactor(0.7)
                        Text(verbatim: model.todayNow.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)))
                            .font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.92))
                    }
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    Spacer()
                    headerButton("calendar", label: tr("History"), dot: model.hasPendingMissedDay) { showingCalendar = true }
                    headerButton("plus", label: tr("New habit"), dot: false) { showingNew = true }
                }
                Spacer(minLength: 0)
                HeroStreakView(hero: vm.hero, reduceMotion: reduceMotion)
            }
            .padding(.top, top + 8)
            .padding(.horizontal, 16)
            .padding(.bottom, 40)
        }
        .frame(height: height)
        .clipped()
    }

    private func headerButton(_ symbol: String, label: String, dot: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(Color("WarmBrown"))
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color("Cream").opacity(0.92)))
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
        .background(RoundedRectangle(cornerRadius: 28).fill(Color("Cream")))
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

    // MARK: Family

    @ViewBuilder private var familySection: some View {
        VStack(spacing: 0) {
            if vm.hasGroups {
                let cards = vm.familyCards
                ForEach(Array(cards.prefix(3).enumerated()), id: \.element.id) { i, card in
                    if i > 0 { Divider().padding(.leading, 70) }
                    FamilyStreakCard(card: card) { selectedTab = 1 }
                }
                if cards.count > 3 {
                    Divider()
                    Button(tr("See all groups")) { selectedTab = 1 }.font(.callout).tint(Color("WarmGreenText")).padding(12)
                }
            } else {
                InviteFamilyCard(selectedTab: $selectedTab)
            }
        }
        .background(RoundedRectangle(cornerRadius: 24).fill(Color("Cream")))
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

/// Shown when the user is in no group: invite family, no fake family.
struct InviteFamilyCard: View {
    @Binding var selectedTab: Int
    var body: some View {
        Button { selectedTab = 1 } label: {
            HStack(spacing: 12) {
                Text(verbatim: "👨‍👩‍👧").font(.system(size: 30)).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Invite family")).font(.headline).foregroundStyle(.primary)
                    Text(tr("Protect a streak together with people you care about.")).font(.subheadline)
                        .foregroundStyle(Color("WarmSecondary"))
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").foregroundStyle(Color("WarmSecondary"))
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Invite family"))
        .accessibilityHint(tr("Protect a streak together with people you care about."))
        .accessibilityAddTraits(.isButton)
    }
}
