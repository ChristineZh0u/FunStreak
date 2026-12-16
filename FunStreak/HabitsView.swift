#if !NO_SCREEN_TIME
import FamilyControls
#endif
import SwiftUI

/// "Best: N days/weeks/months/years", plural-aware, unit by the habit's schedule.
func bestLabel(model: AppModel, habit: Habit.ID) -> String {
    let n = model.best(habit: habit)
    switch model.streakPeriod(habit) {
    case .week: return tr("Best: \(n) weeks")
    case .month: return tr("Best: \(n) months")
    case .year: return tr("Best: \(n) years")
    case nil: return tr("Best: \(n) days")
    }
}

/// "Best streak: N days/weeks/months/years" for the detail screen.
func bestStreakLabel(model: AppModel, habit: Habit.ID) -> String {
    let n = model.best(habit: habit)
    switch model.streakPeriod(habit) {
    case .week: return tr("Best streak: \(n) weeks")
    case .month: return tr("Best streak: \(n) months")
    case .year: return tr("Best streak: \(n) years")
    case nil: return tr("Best streak: \(n) days")
    }
}

/// "N of M this week/month/year" progress for a times-per-period habit's card.
func progressLabel(_ prog: (done: Int, target: Int, period: Period)) -> String {
    switch prog.period {
    case .week: return tr("\(prog.done) of \(prog.target) this week")
    case .month: return tr("\(prog.done) of \(prog.target) this month")
    case .year: return tr("\(prog.done) of \(prog.target) this year")
    }
}

/// The streak-unit label under the big flame: "day/week/month/year streak".
func streakUnitLabel(_ period: Period?) -> String {
    switch period {
    case .week: return tr("week streak")
    case .month: return tr("month streak")
    case .year: return tr("year streak")
    case nil: return tr("day streak")
    }
}

struct HabitsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingNew = false

    var body: some View {
        NavigationStack {
            Group {
                if model.data.habits.isEmpty {
                    ContentUnavailableView(tr("No habits yet"), systemImage: "flame",
                                           description: Text(tr("Tap + to start your first streak.")))
                } else {
                    List {
                        ForEach(model.data.habits) { habit in
                            NavigationLink(value: habit.id) { HabitRow(habit: habit) }
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { model.data.habits[$0].id }
                            ids.forEach(model.deleteHabit)
                        }
                    }
                }
            }
            .campfireScreen()
            .navigationTitle(tr("Fun Streak 🔥"))
            .navigationDestination(for: Habit.ID.self) { HabitDetailView(habitID: $0) }
            .toolbar {
                Button { showingNew = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel(tr("New habit"))
            }
            .navigationDestination(isPresented: $showingNew) { HabitEditor(habit: nil) }
        }
    }
}

/// Settings > All my habits: every habit, personal and group ones, with the group it counts for. Tap one to edit it, plan a
/// break or delete it (behind its ··· menu, which asks first). No swipe-to-delete.
struct AllHabitsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            if model.data.habits.isEmpty {
                Text(tr("No habits yet")).foregroundStyle(Theme.textSecondary)
            }
            ForEach(model.data.habits) { habit in
                NavigationLink(value: AllHabitsRoute.habit(habit.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        HabitRow(habit: habit)
                        let groups = model.sharedStreaks(linkedTo: habit.id).map(\.goal.name)
                        if !groups.isEmpty {
                            Label(tr("In \(ListFormatter.localizedString(byJoining: groups))"), systemImage: "person.2.fill")
                                .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                                .accessibilityIdentifier("habit-group-badge")
                        }
                    }
                }
                .campfireRow()
            }
        }
        .campfireScreen()
        .navigationTitle(tr("All my habits"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum AllHabitsRoute: Hashable { case list, habit(Habit.ID) }

struct HabitRow: View {
    @EnvironmentObject private var model: AppModel
    let habit: Habit

    var body: some View {
        HStack(spacing: 12) {
            Text(habit.emoji).font(.largeTitle)
            VStack(alignment: .leading) {
                Text(habit.name).font(.headline)
                Text(verbatim: bestLabel(model: model, habit: habit.id)).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if model.isCheckedInToday(habit: habit.id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good) }
            Text(verbatim: "🔥 \(model.current(habit: habit.id))").font(.title3.bold())
        }
    }
}

struct HabitDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let habitID: Habit.ID
    @State private var editing = false
    @State private var confirmDelete = false
    @State private var planningBreak = false
    @State private var bounce = 0
    @State private var confirmUndo = false
    @State private var tapGate = TapGate()

    private func buttonText(_ habit: Habit, done: Bool) -> String {
        if habit.sleep != nil { return done ? tr("Goodnight!") : tr("Going to bed") }
        return done ? tr("Done today!") : tr("Tap to check in")
    }

    private func statusText(_ outcome: SleepOutcome) -> String {
        switch outcome {
        case .failed: tr("📱 Phone used after bedtime")
        case .passed: tr("Slept well. Streak kept.")
        default: tr("Goodnight! Your streak goes up after you wake up.")
        }
    }

    var body: some View {
        if let habit = model.habit(habitID) {
            let done = model.isCheckedInToday(habit: habitID)
            // Scrolls: a habit in several groups lists them all below, clear of the floating tab bar.
            ScrollView {
            VStack(spacing: 28) {
                Text(verbatim: "🔥 \(model.current(habit: habitID))")
                    .font(.system(size: 64, weight: .heavy, design: .rounded))
                    .contentTransition(.numericText())
                Text(verbatim: streakUnitLabel(model.streakPeriod(habitID)))
                    .font(.title3).foregroundStyle(Theme.textSecondary)
                Button {
                    guard tapGate.accept() else { return }                 // a double tap must not undo the check-in
                    // Taking back a check-in that has a photo or a note would delete them too: ask first.
                    if done && model.hasPostToday(habitID) { confirmUndo = true; return }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) {
                        model.toggleToday(habit: habitID)
                        bounce += 1
                    }
                } label: {
                    VStack(spacing: 6) {
                        Text(habit.emoji).font(.system(size: 80))
                        Text(buttonText(habit, done: done))
                            .font(.title3.bold())
                    }
                    .frame(width: 230, height: 230)
                    .background(Circle().fill(done ? Theme.good.gradient : Theme.warn.gradient))
                    .foregroundStyle(.white)
                    .shadow(color: (done ? Theme.good : Theme.warn).opacity(0.5), radius: 16, y: 8)
                }
                .buttonStyle(.plain)
                .scaleEffect(done ? 1.0 : 0.95)
                .sensoryFeedback(.success, trigger: bounce)
                .accessibilityLabel(done ? tr("Undo today's check-in") : tr("Check in for today"))
                .alert(tr("Take back this check-in?"), isPresented: $confirmUndo) {
                    Button(tr("Take back"), role: .destructive) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) { model.toggleToday(habit: habitID); bounce += 1 }
                    }
                    Button(tr("Cancel"), role: .cancel) {}
                } message: { Text(tr("This also deletes today's photo and note.")) }
                if let status = model.sleepStatus(habit: habitID) {
                    Text(statusText(status)).font(.callout).multilineTextAlignment(.center).padding(.horizontal)
                }
                if let prog = model.periodProgress(habitID) {
                    Text(verbatim: progressLabel(prog)).font(.callout).foregroundStyle(Theme.textSecondary)
                }
                Text(verbatim: bestStreakLabel(model: model, habit: habitID)).font(.headline)
                // "Shared with N / Invite more" speaks for one group; with several, each group's page invites.
                if model.sharedStreaks(linkedTo: habitID).count < 2 { InviteFriendsRow(habitID: habitID) }
                if !model.sharedStreaks(linkedTo: habitID).isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("In groups")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                        InGroupsList(habitID: habitID)
                    }
                    .padding(Theme.Space.l)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(Color("CreamRow")))
                    .padding(.horizontal, 24)
                    .accessibilityIdentifier("in-groups")
                }
                if !model.upcomingBreaks(habitID).isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(tr("Upcoming breaks")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                        UpcomingBreaksList(habitID: habitID)
                    }
                    .padding(.horizontal, 24)
                }
            }
            .padding(.top, Theme.Space.l)
            .frame(maxWidth: .infinity)
            }
            .contentMargins(.bottom, 96, for: .scrollContent)
            .campfireScreen()
            .navigationTitle(habit.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // The same "···" as the Feed and the group page; Delete in red at the bottom, and it asks first.
                ToolbarItem(placement: .topBarTrailing) {
                    MoreMenu(identifier: "habit-menu") {
                        Button(tr("Edit"), systemImage: "pencil") { editing = true }
                        Button(tr("Plan a break"), systemImage: "calendar.badge.clock") { planningBreak = true }
                        Divider()
                        Button(tr("Delete"), systemImage: "trash", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .sheet(isPresented: $planningBreak) { PlanBreakSheet(habitID: habitID).environmentObject(model) }
            .navigationDestination(isPresented: $editing) { HabitEditor(habit: habit) }
            .confirmationDialog(tr("Delete this habit and its history?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(tr("Delete"), role: .destructive) { model.deleteHabit(habitID); dismiss() }
            } message: {
                let groups = model.sharedStreaks(linkedTo: habitID).map(\.goal.name)
                if !groups.isEmpty {
                    Text(tr("It is in \(ListFormatter.localizedString(byJoining: groups)). You stop counting there, so your friends' group streaks are affected. The groups stay, and you can link another habit or leave."))
                }
            }
        } else {
            ContentUnavailableView(tr("Habit not found"), systemImage: "questionmark")
        }
    }
}

struct HabitEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let habit: Habit?
    /// Owned by this page, created once, so going to the Screen Time page and back keeps the draft.
    @StateObject private var draft: HabitEditorState

    /// `startShared`: Today > Groups > New group streak. Save makes the habit and its group streak, then opens the group.
    init(habit: Habit?, startShared: Bool = false) {
        self.habit = habit
        let state = HabitEditorState(habit: habit)
        if habit == nil && startShared { state.sharedOn = true }
        _draft = StateObject(wrappedValue: state)
    }

    /// Read live: a habit in a shared streak keeps the streak's days (they must match for all friends).
    private var linked: SharedStreak? { model.sharedStreak(linkedTo: draft.habitID) }
    private var linkedAll: [SharedStreak] { model.sharedStreaks(linkedTo: draft.habitID) }
    /// Each person picks their own count only when every group this habit counts for uses the majority rule.
    private var ownCount: Bool { !linkedAll.isEmpty && linkedAll.allSatisfy(\.goal.usesMajority) }

    var body: some View {
        Form {
            Section(tr("Name")) { TextField(tr("Sleep before 11pm"), text: $draft.name) }
            .campfireRow()
            Section(tr("Emoji")) { EmojiPickerRow(emoji: $draft.emoji) }
            .campfireRow()
            Section {
                if linked == nil {
                    NavigationLink {
                        SchedulePickerView(schedule: $draft.schedule)
                    } label: {
                        HStack {
                            Label(tr("Repeat"), systemImage: "calendar")
                            Spacer()
                            Text(verbatim: draft.schedule.summary).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .accessibilityIdentifier("repeat-row")
                } else {
                    // Shared days: shown, not a button, with the reason right under it (VoiceOver reads both).
                    HStack {
                        Label(tr("Repeat"), systemImage: "calendar")
                        Spacer()
                        Text(verbatim: draft.schedule.summary).foregroundStyle(Theme.textSecondary)
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("repeat-row")
                    // D7: in a majority group each person picks their own count; it applies at once (D2).
                    if ownCount, case .timesPerPeriod(let per, let n) = draft.schedule {
                        Stepper(value: Binding(get: { n }, set: { draft.schedule = .timesPerPeriod(per, $0) }), in: 1...Schedule.maxTimes(per)) {
                            Text(tr("My target: \(String(n)) per \(per == .week ? tr("week") : tr("period"))"))
                        }
                        .accessibilityIdentifier("my-target")
                    }
                }
            } footer: {
                if linked != nil {
                    Text(tr("Days are shared with friends, so they can't change here.")).foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("repeat-locked-note")
                    if ownCount, case .timesPerPeriod = draft.schedule {
                        Text(tr("Your target is yours. A change counts from now, unless you already met this week's target.")).foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .campfireRow()
            #if !NO_SCREEN_TIME
            if !linkedAll.isEmpty {
                Section(tr("In groups")) { InGroupsList(habitID: draft.habitID) }
                    .campfireRow()
            }
            SleepSection(draft: draft)          // Screen Time is optional: the section only asks for access when the person turns a sleep habit on
            ScreenLimitSection(draft: draft, locked: linked != nil && !draft.limitOn)
            #endif
            if let problem = draft.problem {
                Section { Text(problem).foregroundStyle(Theme.warn) }
                .campfireRow()
            }
        }
        .campfireScreen()
        .navigationTitle(habit == nil ? (draft.sharedOn ? tr("New group streak") : tr("New habit")) : tr("Edit habit"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("Save")) { save() }.disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func save() {
        // The habit is saved either way. If the phone check cannot start, the message stays and the page stays open.
        // A second Save updates the same habit (the draft keeps one id), so nothing is added twice.
        if draft.save(into: model) { dismiss() }
    }
}

/// Plans a break (a date range) ahead of time. Every day in it is excused: it neither breaks nor adds to the streak.
/// A break is at most 14 days and can't start more than 60 days ahead. A group habit's break is a request the group answers.
struct PlanBreakSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let habitID: Habit.ID

    @State private var start = Date()
    @State private var end = Date()
    @State private var reason: ExceptionReason = .vacation
    @State private var note = ""
    @State private var shareNote = false
    @State private var message: String?

    private var isShared: Bool { model.isHabitShared(habitID) }

    /// The longest break allowed now: 14 days, or fewer when fewer excused days are left.
    private var maxLength: Int { min(ExceptionRules.maxBreakLength, model.allowance(habitID).left) }

    /// The end picker stops at the longest break allowed from the chosen start.
    private var endRange: ClosedRange<Date> {
        let to = LocalDay(start, in: model.timeZone).adding(max(0, maxLength - 1)).start(in: model.timeZone)
        return start...max(start, to)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { AllowanceSummary(allowance: model.allowance(habitID)) }
                .campfireRow()
                Section {
                    DatePicker(tr("From"), selection: $start, displayedComponents: .date)
                    DatePicker(tr("To"), selection: $end, in: endRange, displayedComponents: .date)
                        .accessibilityIdentifier("plan-break-end")
                } footer: {
                    if maxLength == 1 {
                        Text(tr("1 day left, so your break can be at most 1 day"))
                    } else if maxLength < ExceptionRules.maxBreakLength {
                        Text(tr("\(maxLength) days left, so your break can be at most \(maxLength) days"))
                    }
                }
                .campfireRow()
                Section(tr("Upcoming breaks")) { UpcomingBreaksList(habitID: habitID) }
                .campfireRow()
                Section {
                    Picker(tr("Reason"), selection: $reason) {
                        ForEach(ExceptionReason.allCases, id: \.self) { r in
                            Text(verbatim: "\(r.icon)  \(reasonText(r))").tag(r)
                        }
                    }
                }
                .campfireRow()
                Section {
                    TextField(tr("Note (optional)"), text: $note, axis: .vertical)
                        .onChange(of: note) { _, v in if v.count > 80 { note = String(v.prefix(80)) } }
                    if isShared { Toggle(tr("Share this note with the people in the shared streak"), isOn: $shareNote) }
                }
                .campfireRow()
                if let message { Section { Text(verbatim: message).foregroundStyle(Theme.warn) }.campfireRow() }
            }
            .campfireScreen()
            .navigationTitle(Text(tr("Plan a break")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { submit() }.accessibilityIdentifier("plan-break-save") }
            }
        }
    }

    private func submit() {
        let tz = model.timeZone
        let result = model.planBreak(habit: habitID, start: model.pickedDay(start), end: model.pickedDay(end),
                                     reason: reason, note: note, shareNote: shareNote)
        switch result {
        case .granted, .autoApproved, .requested: dismiss()
        case .denied(let why): message = why
        }
    }

    private func reasonText(_ r: ExceptionReason) -> String {
        switch r {
        case .vacation: tr("Vacation")
        case .emergency: tr("Emergency")
        case .sick: tr("Sick")
        case .other: tr("Other")
        }
    }
}

/// Picks how often a habit repeats: every day, certain weekdays, N times a week, or every N days.
/// Works inside the New Habit form and on every iOS 17+ layout (a pushed Form).
struct SchedulePickerView: View {
    @Binding var schedule: Schedule

    /// The kind the user is editing. Separate from `schedule` so switching kinds keeps sensible parameters.
    private enum Kind: Hashable { case daily, weekdays, timesPerWeek, timesPerMonth, timesPerYear, everyNDays }
    @State private var kind: Kind = .daily
    @State private var weekdays: Set<Int> = [2, 4, 6]   // Mon, Wed, Fri by default (1=Sun)
    @State private var perWeek = 3
    @State private var perMonth = 10
    @State private var perYear = 50
    @State private var everyN = 2
    @State private var start = Date()

    var body: some View {
        Form {
            Picker(tr("Repeat"), selection: $kind) {
                Text(tr("Every day")).tag(Kind.daily)
                Text(tr("Certain weekdays")).tag(Kind.weekdays)
                Text(tr("Times a week")).tag(Kind.timesPerWeek)
                Text(tr("Times a month")).tag(Kind.timesPerMonth)
                Text(tr("Times a year")).tag(Kind.timesPerYear)
                Text(tr("Every N days")).tag(Kind.everyNDays)
            }
            .pickerStyle(.inline)
            .campfireRow()

            switch kind {
            case .daily:
                EmptyView()
            case .weekdays:
                Section(tr("Pick the days")) {
                    ForEach(orderedWeekdays(), id: \.self) { wd in
                        Button {
                            if weekdays.contains(wd) { weekdays.remove(wd) } else { weekdays.insert(wd) }
                        } label: {
                            HStack {
                                Text(verbatim: Schedule.weekdayShort(wd))
                                Spacer()
                                if weekdays.contains(wd) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                }
                .campfireRow()
            case .timesPerWeek:
                Section {
                    Stepper(tr("\(perWeek) times a week"), value: $perWeek, in: 1...Schedule.maxTimes(.week))
                } footer: { Text(tr("A week where you hit the target keeps your streak.")) }
                .campfireRow()
            case .timesPerMonth:
                Section {
                    Stepper(tr("\(perMonth) times a month"), value: $perMonth, in: 1...Schedule.maxTimes(.month))
                } footer: { Text(tr("A month where you hit the target keeps your streak.")) }
                .campfireRow()
            case .timesPerYear:
                Section {
                    Stepper(tr("\(perYear) times a year"), value: $perYear, in: 1...Schedule.maxTimes(.year))
                } footer: { Text(tr("A year where you hit the target keeps your streak.")) }
                .campfireRow()
            case .everyNDays:
                Section {
                    Stepper(tr("Every \(everyN) days"), value: $everyN, in: Schedule.minEveryN...Schedule.maxEveryN)
                    DatePicker(tr("Starting"), selection: $start, displayedComponents: .date)
                }
                .campfireRow()
            }
        }
        .campfireScreen()
        .navigationTitle(tr("Repeat"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: kind) { _, _ in write() }
        .onChange(of: weekdays) { _, _ in write() }
        .onChange(of: perWeek) { _, _ in write() }
        .onChange(of: perMonth) { _, _ in write() }
        .onChange(of: perYear) { _, _ in write() }
        .onChange(of: everyN) { _, _ in write() }
        .onChange(of: start) { _, _ in write() }
    }

    /// Weekdays in the user's week order (first weekday first).
    private func orderedWeekdays() -> [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { ((first - 1 + $0) % 7) + 1 }
    }

    private func load() {
        switch schedule {
        case .daily: kind = .daily
        case .weekdays(let set): kind = .weekdays; if !set.isEmpty { weekdays = set }
        case .timesPerPeriod(.week, let n): kind = .timesPerWeek; perWeek = n
        case .timesPerPeriod(.month, let n): kind = .timesPerMonth; perMonth = n
        case .timesPerPeriod(.year, let n): kind = .timesPerYear; perYear = n
        case .everyNDays(let n, let s): kind = .everyNDays; everyN = n; start = s.start(in: .current)
        }
    }

    private func write() {
        switch kind {
        case .daily: schedule = .daily
        case .weekdays: schedule = weekdays.isEmpty ? .daily : .weekdays(weekdays)
        case .timesPerWeek: schedule = .timesPerPeriod(.week, perWeek)
        case .timesPerMonth: schedule = .timesPerPeriod(.month, perMonth)
        case .timesPerYear: schedule = .timesPerPeriod(.year, perYear)
        case .everyNDays: schedule = .everyNDays(n: everyN, start: LocalDay(start, in: .current))
        }
    }
}
