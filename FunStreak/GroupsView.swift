import CloudKit
import SwiftUI

/// Whether this phone is signed in to iCloud. A protocol so tests and previews need no account.
protocol ICloudStatusProviding {
    func isSignedIn() async -> Bool
}

struct CloudKitAccountStatus: ICloudStatusProviding {
    func isSignedIn() async -> Bool {
        let status = try? await CKContainer(identifier: "iCloud.com.christinezhou.funstreak").accountStatus()
        return status == .available
    }
}

struct GroupsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showingNew = false
    @State private var signedIn = true
    var iCloud: ICloudStatusProviding = CloudKitAccountStatus()

    var body: some View {
        NavigationStack {
            List {
                if !signedIn {
                    Section {
                        Label(tr("Sign in to iCloud in Settings to use groups. Your own habits still work."), systemImage: "icloud.slash")
                            .font(.callout)
                    }
                }
                if model.data.groups.isEmpty {
                    ContentUnavailableView(tr("No groups yet"), systemImage: "person.3",
                                           description: Text(model.data.habits.isEmpty
                                                             ? tr("Make a habit first, then start a group.")
                                                             : tr("Tap + to start a group with friends.")))
                        .listRowBackground(Color.clear)
                } else {
                    ForEach(model.data.groups) { group in
                        NavigationLink(value: group.id) { GroupRow(group: group) }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { model.data.groups[$0].id }
                        ids.forEach(model.deleteGroup)
                    }
                }
            }
            .navigationTitle(tr("Groups"))
            .navigationDestination(for: FriendGroup.ID.self) { GroupDetailView(groupID: $0) }
            .navigationDestination(isPresented: $showingNew) { GroupEditor() }
            .toolbar {
                Button { showingNew = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel(tr("New group"))
            }
            .task { signedIn = await iCloud.isSignedIn() }
        }
    }
}

struct GroupRow: View {
    @EnvironmentObject private var model: AppModel
    let group: FriendGroup

    var body: some View {
        HStack {
            Text(verbatim: group.emoji).font(.largeTitle)
            VStack(alignment: .leading) {
                Text(verbatim: group.name).font(.headline)
                Text(tr("\(group.members.filter { $0.state == .approved }.count) people"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(verbatim: "🔥 \(model.flameStatus(group).flame)").font(.title3.bold())
        }
    }
}

struct GroupDetailView: View {
    @EnvironmentObject private var model: AppModel
    let groupID: FriendGroup.ID
    @State private var pretendName = ""

    var body: some View {
        if let group = model.group(groupID) {
            if model.myMembership(group)?.state == .pending {
                PendingGroupView(group: group)
            } else {
                content(group)
            }
        } else {
            ContentUnavailableView(tr("Group not found"), systemImage: "questionmark")
        }
    }

    @ViewBuilder private func content(_ group: FriendGroup) -> some View {
        let status = model.flameStatus(group)
        List {
            Section {
                VStack(spacing: 4) {
                    Text(verbatim: "🔥 \(status.flame)").font(.system(size: 48, weight: .heavy, design: .rounded))
                    Text(tr("Group flame")).font(.headline)
                    if !status.waitingOn.isEmpty {
                        Text(tr("Waiting for \(names(status.waitingOn, in: group))")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let latest = group.suggestedGoal?.latestBedtimeMinutes {
                        Text(tr("Latest bedtime: \(TimeText.minutes(latest))")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
            }

            let pending = group.members.filter { $0.state == .pending }
            if !pending.isEmpty {
                Section(tr("Requests to join")) {
                    ForEach(pending) { m in
                        HStack {
                            Text(tr("\(m.displayName) wants to join"))
                            Spacer()
                            Button(tr("Decline")) { model.decline(group: group.id, member: m.memberID) }
                                .buttonStyle(.bordered)
                            Button(tr("Allow")) { model.approve(group: group.id, member: m.memberID) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }

            Section {
                ForEach(Array(model.leaderboard(group).enumerated()), id: \.element.id) { rank, row in
                    MemberRow(group: group, rank: rank, row: row)
                }
            } header: {
                Text(tr("Members"))
            } footer: {
                if group.isDemo { Text(tr("Demo group: these people are pretend and stay on this phone.")) }
                Text(tr("Tap an emoji to check in for that person today."))
            }

            MyLinksSection(group: group)

            if let goal = group.suggestedGoal, !model.data.habits.contains(where: { $0.name == goal.name && model.isLinked(group: group, habit: $0.id) }) {
                Section(tr("Suggested goal")) {
                    Button(tr("Add “\(goal.name)” to my habits")) { model.addSuggestedHabit(group: group.id) }
                }
            }

            Section(tr("Pretend people (for trying it out)")) {
                TextField(tr("Name"), text: $pretendName)
                Button(tr("Add a pretend join request")) {
                    let name = pretendName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    model.addPendingDemoMember(group: group.id, name: name)
                    pretendName = ""
                }
            }
        }
        .navigationTitle(Text(verbatim: "\(group.emoji) \(group.name)"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func names(_ ids: [UUID], in group: FriendGroup) -> String {
        ids.compactMap { id in group.members.first { $0.memberID == id }?.displayName }.joined(separator: ", ")
    }
}

/// What a joiner sees before someone lets them in (D2): only the name and how many people are in it.
struct PendingGroupView: View {
    let group: FriendGroup

    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: group.emoji).font(.system(size: 72))
            Text(verbatim: group.name).font(.title.bold())
            Text(tr("\(group.members.filter { $0.state == .approved }.count) people")).foregroundStyle(.secondary)
            Label(tr("Waiting for someone in the group to let you in."), systemImage: "hourglass")
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}

struct MemberRow: View {
    @EnvironmentObject private var model: AppModel
    let group: FriendGroup
    let rank: Int
    let row: AppModel.Standing

    var body: some View {
        let inactive = model.isInactive(row.member)
        HStack(spacing: 10) {
            Text(verbatim: medal(rank)).font(.title3).frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: row.member.displayName).font(.headline)
                    if inactive { Text(tr("Inactive")).font(.caption2).padding(.horizontal, 6).background(Capsule().fill(.gray.opacity(0.2))) }
                }
                HStack(spacing: 6) {
                    let links = group.links(of: row.member.memberID).filter { $0.unlinkedDay == nil }
                    if links.isEmpty { Text(tr("No habits linked yet")).font(.caption).foregroundStyle(.secondary) }
                    ForEach(links, id: \.habitID) { link in chip(link) }
                }
            }
            Spacer()
            Text(verbatim: "🔥 \(row.current)").font(.title3.bold())
        }
        .opacity(inactive ? 0.45 : 1)
    }

    private func chip(_ link: GroupLink) -> some View {
        let state = model.chipState(habit: link.habitID, member: row.member.memberID)
        let emoji = model.habit(link.habitID)?.emoji ?? "⭐️"
        let mark: String = switch state { case .done: "✓"; case .waiting: "🌙"; case .failed: "✗"; case .notYet: "" }
        let label: String = switch state {
        case .done: tr("Done"); case .waiting: tr("Waiting"); case .failed: tr("Missed"); case .notYet: tr("Not yet")
        }
        return Button {
            withAnimation { model.toggleToday(habit: link.habitID, member: row.member.memberID) }
        } label: {
            Text(verbatim: "\(emoji)\(mark)")
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(state == .done ? Color.green.opacity(0.25) : state == .failed ? Color.red.opacity(0.2) : Color.gray.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "\(row.member.displayName), \(model.habit(link.habitID)?.name ?? "")"))
        .accessibilityValue(Text(verbatim: label))
    }

    private func medal(_ rank: Int) -> String {
        ["🥇", "🥈", "🥉"].indices.contains(rank) ? ["🥇", "🥈", "🥉"][rank] : "\(rank + 1)"
    }
}

/// My own habits in this group: link or unlink, and what the group may see.
struct MyLinksSection: View {
    @EnvironmentObject private var model: AppModel
    let group: FriendGroup

    var body: some View {
        Section(tr("My habits in this group")) {
            ForEach(model.data.habits) { habit in
                let linked = model.isLinked(group: group, habit: habit.id)
                Toggle(isOn: Binding(get: { linked }, set: { model.setLinked(group: group.id, habit: habit.id, $0) })) {
                    Text(verbatim: "\(habit.emoji) \(habit.name)")
                }
                if linked, let link = group.links.first(where: { $0.memberID == AppData.meID && $0.habitID == habit.id && $0.unlinkedDay == nil }) {
                    Toggle(tr("Show my streak from before I joined"), isOn: Binding(
                        get: { link.showHistory },
                        set: { model.setPrivacy(group: group.id, habit: habit.id, showHistory: $0, showBedtime: link.showBedtime) }))
                        .font(.caption)
                    if habit.sleep != nil {
                        Toggle(tr("Show my bedtime"), isOn: Binding(
                            get: { link.showBedtime },
                            set: { model.setPrivacy(group: group.id, habit: habit.id, showHistory: link.showHistory, showBedtime: $0) }))
                            .font(.caption)
                    }
                }
            }
        }
    }
}

struct GroupEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var emoji = "👨‍👩‍👧"
    @State private var linked = Set<Habit.ID>()
    @State private var goalOn = false
    @State private var goalName = tr("Sleep on time")
    @State private var bedtimeRuleOn = false
    @State private var latest = 60   // 01:00
    @State private var names: [String] = [""]

    private static let emojis = ["👨‍👩‍👧", "👫", "🏃", "😴", "💪", "📚", "🌱", "⭐️"]
    /// Allowed rule times: 21:00 to 03:00, every 30 minutes.
    private static let ruleTimes = (0...12).map { (21 * 60 + $0 * 30) % (24 * 60) }

    var body: some View {
        Form {
            Section(tr("Group name")) { TextField(tr("Family"), text: $name) }
            Section(tr("Emoji")) {
                HStack {
                    ForEach(Self.emojis, id: \.self) { e in
                        Text(verbatim: e).font(.title)
                            .padding(2)
                            .background(RoundedRectangle(cornerRadius: 8).fill(e == emoji ? Color.orange.opacity(0.3) : .clear))
                            .onTapGesture { emoji = e }
                    }
                }
            }
            Section(tr("Link my habits")) {
                if model.data.habits.isEmpty { Text(tr("No habits linked yet")).foregroundStyle(.secondary) }
                ForEach(model.data.habits) { habit in
                    Toggle(isOn: Binding(get: { linked.contains(habit.id) },
                                         set: { if $0 { linked.insert(habit.id) } else { linked.remove(habit.id) } })) {
                        Text(verbatim: "\(habit.emoji) \(habit.name)")
                    }
                }
            }
            Section(tr("Suggested goal")) {
                Toggle(tr("Suggested goal"), isOn: $goalOn)
                if goalOn {
                    TextField(tr("Goal name"), text: $goalName)
                    Toggle(tr("Set a latest bedtime"), isOn: $bedtimeRuleOn)
                    if bedtimeRuleOn {
                        Picker(tr("Latest bedtime"), selection: $latest) {
                            ForEach(Self.ruleTimes, id: \.self) { Text(verbatim: TimeText.minutes($0)).tag($0) }
                        }
                    }
                }
            }
            Section(tr("Pretend people (for trying it out)")) {
                ForEach(names.indices, id: \.self) { i in TextField(tr("Name"), text: $names[i]) }
                Button(tr("Add another"), systemImage: "plus.circle") { names.append("") }
            }
        }
        .navigationTitle(tr("New group"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(tr("Create")) {
                    let goal = goalOn ? SuggestedGoal(name: goalName.trimmingCharacters(in: .whitespaces), emoji: bedtimeRuleOn ? "😴" : "⭐️",
                                                      latestBedtimeMinutes: bedtimeRuleOn ? latest : nil) : nil
                    model.addGroup(name: name.trimmingCharacters(in: .whitespaces), emoji: emoji,
                                   habitIDs: model.data.habits.map(\.id).filter(linked.contains),
                                   demoMembers: names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                                   suggestedGoal: goal)
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
