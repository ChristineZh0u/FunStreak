import SwiftUI

struct HabitsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingNew = false

    var body: some View {
        NavigationStack {
            Group {
                if model.data.habits.isEmpty {
                    ContentUnavailableView("No habits yet", systemImage: "flame",
                                           description: Text("Tap + to start your first streak."))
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
            .navigationTitle("Fun Streak 🔥")
            .navigationDestination(for: Habit.ID.self) { HabitDetailView(habitID: $0) }
            .toolbar {
                Button { showingNew = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New habit")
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
                Text("Best: \(model.best(habit: habit.id)) days").font(.caption).foregroundStyle(.secondary)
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

    var body: some View {
        if let habit = model.habit(habitID) {
            let done = model.isCheckedInToday(habit: habitID)
            VStack(spacing: 28) {
                Spacer()
                Text(verbatim: "🔥 \(model.current(habit: habitID))")
                    .font(.system(size: 64, weight: .heavy, design: .rounded))
                    .contentTransition(.numericText())
                Text("day streak")
                    .font(.title3).foregroundStyle(.secondary)
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) {
                        model.toggleToday(habit: habitID)
                        bounce += 1
                    }
                } label: {
                    VStack(spacing: 6) {
                        Text(habit.emoji).font(.system(size: 80))
                        Text(done ? LocalizedStringKey("Done today!") : LocalizedStringKey("Tap to check in"))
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
                .accessibilityLabel(done ? String(localized: "Undo today's check-in") : String(localized: "Check in for today"))
                Text("Best streak: \(model.best(habit: habitID)) days").font(.headline)
                Spacer()
            }
            .frame(maxWidth: .infinity)
            .navigationTitle(habit.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Menu {
                    Button("Edit", systemImage: "pencil") { editing = true }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle") }
            }
            .sheet(isPresented: $editing) { HabitEditor(habit: habit) }
            .confirmationDialog("Delete this habit and its history?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { model.deleteHabit(habitID); dismiss() }
            }
        } else {
            ContentUnavailableView("Habit not found", systemImage: "questionmark")
        }
    }
}

struct HabitEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let habit: Habit?
    @State private var name = ""
    @State private var emoji = "💪"

    private static let choices = ["💪", "😴", "🏃", "📚", "💧", "🧘", "🥗", "🎸", "🧹", "🚴", "✍️", "🦷"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Sleep before 11pm", text: $name) }
                Section("Emoji") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6)) {
                        ForEach(Self.choices, id: \.self) { e in
                            Text(e).font(.largeTitle)
                                .padding(4)
                                .background(RoundedRectangle(cornerRadius: 10).fill(e == emoji ? Color.orange.opacity(0.3) : .clear))
                                .onTapGesture { emoji = e }
                        }
                    }
                    TextField("Or type your own", text: $emoji)
                        .onChange(of: emoji) { _, new in if new.count > 2 { emoji = String(new.suffix(1)) } }
                }
                Section { Label("Every day", systemImage: "calendar") }
            }
            .navigationTitle(habit == nil ? LocalizedStringKey("New habit") : LocalizedStringKey("Edit habit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear { if let habit { name = habit.name; emoji = habit.emoji } }
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        let e = emoji.isEmpty ? "⭐️" : emoji
        if var habit { habit.name = n; habit.emoji = e; model.updateHabit(habit) }
        else { model.addHabit(name: n, emoji: e) }
        dismiss()
    }
}
