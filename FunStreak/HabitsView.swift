#if !NO_SCREEN_TIME
import FamilyControls
#endif
import SwiftUI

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

struct HabitRow: View {
    @EnvironmentObject private var model: AppModel
    let habit: Habit

    var body: some View {
        HStack(spacing: 12) {
            Text(habit.emoji).font(.largeTitle)
            VStack(alignment: .leading) {
                Text(habit.name).font(.headline)
                Text(tr("Best: \(model.best(habit: habit.id)) days")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isCheckedInToday(habit: habit.id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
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

    private func buttonText(_ habit: Habit, done: Bool) -> String {
        if habit.sleep != nil { return done ? tr("Goodnight!") : tr("Going to bed") }
        return done ? tr("Done today!") : tr("Tap to check in")
    }

    private func statusText(_ outcome: SleepOutcome) -> String {
        switch outcome {
        case .failed: tr("📱 Phone used after bedtime")
        case .passed: tr("Slept well. Streak kept.")
        default: tr("Sleeping. Your streak is settled in the morning.")
        }
    }

    var body: some View {
        if let habit = model.habit(habitID) {
            let done = model.isCheckedInToday(habit: habitID)
            VStack(spacing: 28) {
                Spacer()
                Text(verbatim: "🔥 \(model.current(habit: habitID))")
                    .font(.system(size: 64, weight: .heavy, design: .rounded))
                    .contentTransition(.numericText())
                Text(tr("day streak"))
                    .font(.title3).foregroundStyle(.secondary)
                Button {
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
                    .background(Circle().fill(done ? Color.green.gradient : Color.orange.gradient))
                    .foregroundStyle(.white)
                    .shadow(color: (done ? Color.green : .orange).opacity(0.5), radius: 16, y: 8)
                }
                .buttonStyle(.plain)
                .scaleEffect(done ? 1.0 : 0.95)
                .sensoryFeedback(.success, trigger: bounce)
                .accessibilityLabel(done ? tr("Undo today's check-in") : tr("Check in for today"))
                if let status = model.sleepStatus(habit: habitID) {
                    Text(statusText(status)).font(.callout).multilineTextAlignment(.center).padding(.horizontal)
                }
                Text(tr("Best streak: \(model.best(habit: habitID)) days")).font(.headline)
                let usage = model.excusedUsage(habitID)
                Text(tr("\(usage.used) of 14 used")).font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .navigationTitle(habit.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button(tr("Edit"), systemImage: "pencil") { editing = true }
                    Button(tr("Plan a break"), systemImage: "calendar.badge.clock") { planningBreak = true }
                    Button(tr("Delete"), systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle") }
            }
            .sheet(isPresented: $planningBreak) { PlanBreakSheet(habitID: habitID).environmentObject(model) }
            .navigationDestination(isPresented: $editing) { HabitEditor(habit: habit) }
            .confirmationDialog(tr("Delete this habit and its history?"), isPresented: $confirmDelete, titleVisibility: .visible) {
                Button(tr("Delete"), role: .destructive) { model.deleteHabit(habitID); dismiss() }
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

    init(habit: Habit?) {
        self.habit = habit
        _draft = StateObject(wrappedValue: HabitEditorState(habit: habit))
    }

    private static let choices = ["💪", "😴", "🏃", "📚", "💧", "🧘", "🥗", "🎸", "🧹", "🚴", "✍️", "🦷"]

    var body: some View {
        Form {
            Section(tr("Name")) { TextField(tr("Sleep before 11pm"), text: $draft.name) }
            Section(tr("Emoji")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6)) {
                    ForEach(Self.choices, id: \.self) { e in
                        Text(e).font(.largeTitle)
                            .padding(4)
                            .background(RoundedRectangle(cornerRadius: 10).fill(e == draft.emoji ? Color.orange.opacity(0.3) : .clear))
                            .onTapGesture { draft.emoji = e }
                    }
                }
                TextField(tr("Or type your own"), text: $draft.emoji)
                    .onChange(of: draft.emoji) { _, new in if new.count > 2 { draft.emoji = String(new.suffix(1)) } }
            }
            Section { Label(tr("Every day"), systemImage: "calendar") }
            SleepSection(draft: draft)
            if let problem = draft.problem {
                Section { Text(problem).foregroundStyle(.orange) }
            }
        }
        .navigationTitle(habit == nil ? tr("New habit") : tr("Edit habit"))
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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(tr("From"), selection: $start, displayedComponents: .date)
                    DatePicker(tr("To"), selection: $end, in: start..., displayedComponents: .date)
                }
                Section {
                    Picker(tr("Reason"), selection: $reason) {
                        ForEach(ExceptionReason.allCases, id: \.self) { r in
                            Text(verbatim: "\(r.icon)  \(reasonText(r))").tag(r)
                        }
                    }
                }
                Section {
                    TextField(tr("Note (optional)"), text: $note, axis: .vertical)
                        .onChange(of: note) { _, v in if v.count > 80 { note = String(v.prefix(80)) } }
                    if isShared { Toggle(tr("Share this note with the group"), isOn: $shareNote) }
                } footer: {
                    let usage = model.excusedUsage(habitID)
                    Text(tr("\(usage.used) of 14 used"))
                }
                if let message { Section { Text(verbatim: message).foregroundStyle(.secondary) } }
            }
            .navigationTitle(Text(tr("Plan a break")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { submit() } }
            }
        }
    }

    private func submit() {
        let tz = model.timeZone
        let result = model.planBreak(habit: habitID, start: LocalDay(start, in: tz), end: LocalDay(end, in: tz),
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
