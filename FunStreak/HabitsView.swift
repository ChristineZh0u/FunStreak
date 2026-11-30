import FamilyControls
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
            .sheet(isPresented: $showingNew) { HabitEditor(habit: nil) }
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
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .navigationTitle(habit.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button(tr("Edit"), systemImage: "pencil") { editing = true }
                    Button(tr("Delete"), systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle") }
            }
            .sheet(isPresented: $editing) { HabitEditor(habit: habit) }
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
    @State private var name = ""
    @State private var emoji = "💪"
    @State private var sleepOn = false
    @State private var sleep = SleepSettings()
    @State private var selection = FamilyActivitySelection()
    @State private var monitoringMessage: String?

    private static let choices = ["💪", "😴", "🏃", "📚", "💧", "🧘", "🥗", "🎸", "🧹", "🚴", "✍️", "🦷"]

    var body: some View {
        NavigationStack {
            Form {
                Section(tr("Name")) { TextField(tr("Sleep before 11pm"), text: $name) }
                Section(tr("Emoji")) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6)) {
                        ForEach(Self.choices, id: \.self) { e in
                            Text(e).font(.largeTitle)
                                .padding(4)
                                .background(RoundedRectangle(cornerRadius: 10).fill(e == emoji ? Color.orange.opacity(0.3) : .clear))
                                .onTapGesture { emoji = e }
                        }
                    }
                    TextField(tr("Or type your own"), text: $emoji)
                        .onChange(of: emoji) { _, new in if new.count > 2 { emoji = String(new.suffix(1)) } }
                }
                Section { Label(tr("Every day"), systemImage: "calendar") }
                SleepSection(enabled: $sleepOn, settings: $sleep, selection: $selection)
                if let monitoringMessage {
                    Section { Text(monitoringMessage).foregroundStyle(.orange) }
                }
            }
            .navigationTitle(habit == nil ? tr("New habit") : tr("Edit habit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Save")) { save() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if let habit {
                    name = habit.name; emoji = habit.emoji
                    sleepOn = habit.sleep != nil; sleep = habit.sleep ?? SleepSettings()
                    selection = SelectionStore.load(habit.id)
                }
            }
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        let e = emoji.isEmpty ? "⭐️" : emoji
        let saved: Habit
        if var habit {
            habit.name = n; habit.emoji = e; habit.sleep = sleepOn ? sleep : nil
            model.updateHabit(habit)
            saved = habit
        } else {
            saved = model.addHabit(name: n, emoji: e, sleep: sleepOn ? sleep : nil)
        }
        // The habit is saved either way. If the phone check cannot start, say why and let the user close.
        if let message = model.syncMonitoring(for: saved, selection: selection) { monitoringMessage = message }
        else { dismiss() }
    }
}
