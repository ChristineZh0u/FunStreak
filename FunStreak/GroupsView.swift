import SwiftUI

struct GroupsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingNew = false

    var body: some View {
        NavigationStack {
            Group {
                if model.data.groups.isEmpty {
                    ContentUnavailableView(tr("No groups yet"), systemImage: "person.3",
                                           description: Text(model.data.habits.isEmpty
                                                             ? tr("Make a habit first, then start a group.")
                                                             : tr("Tap + to start a group with friends.")))
                } else {
                    List {
                        ForEach(model.data.groups) { group in
                            NavigationLink(value: group.id) {
                                HStack {
                                    Text(verbatim: group.emoji).font(.largeTitle)
                                    VStack(alignment: .leading) {
                                        Text(group.name).font(.headline)
                                        Text(tr("\(group.members.count) people")).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { model.data.groups[$0].id }
                            ids.forEach(model.deleteGroup)
                        }
                    }
                }
            }
            .navigationTitle(tr("Groups"))
            .navigationDestination(for: FriendGroup.ID.self) { GroupDetailView(groupID: $0) }
            .toolbar {
                Button { showingNew = true } label: { Image(systemName: "plus") }
                    .disabled(model.data.habits.isEmpty)
                    .accessibilityLabel(tr("New group"))
            }
            .sheet(isPresented: $showingNew) { GroupEditor() }
        }
    }
}

struct GroupDetailView: View {
    @EnvironmentObject private var model: AppModel
    let groupID: FriendGroup.ID

    var body: some View {
        if let group = model.group(groupID), let habit = group.links(of: AppData.meID).first.flatMap({ model.habit($0.habitID) }) {
            List {
                Section {
                    ForEach(Array(model.leaderboard(group).enumerated()), id: \.element.id) { rank, row in
                        HStack(spacing: 12) {
                            Text(medal(rank)).font(.title2).frame(width: 36)
                            VStack(alignment: .leading) {
                                Text(row.member.displayName).font(.headline)
                                Text(tr("Best: \(row.best) days")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(verbatim: "🔥 \(row.current)").font(.title3.bold())
                            Button {
                                withAnimation { model.toggleToday(habit: habit.id, member: row.member.id) }
                            } label: {
                                Image(systemName: row.doneToday ? "checkmark.circle.fill" : "circle")
                                    .font(.title)
                                    .foregroundStyle(row.doneToday ? .green : .gray)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tr("\(row.member.displayName) checked in today"))
                            .accessibilityValue(row.doneToday ? tr("Yes") : tr("No"))
                        }
                    }
                } header: {
                    Text(verbatim: "\(habit.emoji) \(habit.name)")
                } footer: {
                    Text(tr("Demo mode: tap a circle to check in for that person today."))
                }
            }
            .navigationTitle(group.name)
        } else {
            ContentUnavailableView(tr("Group not found"), systemImage: "questionmark")
        }
    }

    private func medal(_ rank: Int) -> String {
        ["🥇", "🥈", "🥉"].indices.contains(rank) ? ["🥇", "🥈", "🥉"][rank] : "\(rank + 1)"
    }
}

struct GroupEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var habitID: Habit.ID?
    @State private var names: [String] = [""]

    var body: some View {
        NavigationStack {
            Form {
                Section(tr("Group name")) { TextField(tr("Family"), text: $name) }
                Section(tr("Habit")) {
                    Picker(tr("Habit"), selection: $habitID) {
                        ForEach(model.data.habits) { Text(verbatim: "\($0.emoji) \($0.name)").tag(Optional($0.id)) }
                    }
                }
                Section(tr("Friends (you are added for free)")) {
                    ForEach(names.indices, id: \.self) { i in
                        TextField(tr("Name"), text: $names[i])
                    }
                    Button(tr("Add another"), systemImage: "plus.circle") { names.append("") }
                }
            }
            .navigationTitle(tr("New group"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Create")) {
                        guard let habitID else { return }
                        model.addGroup(name: name.trimmingCharacters(in: .whitespaces), habitIDs: [habitID],
                                       demoMembers: names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || habitID == nil)
                }
            }
            .onAppear { habitID = habitID ?? model.data.habits.first?.id }
        }
    }
}
