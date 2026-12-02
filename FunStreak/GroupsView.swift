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
    @State private var showingJoin = false

    /// Shown first-run, before anyone tries to share: iCloud is needed for real groups, not for my own habits.
    private var needsICloud: Bool { model.cloudEnabled && (model.cloudStatus == .noAccount || model.cloudStatus == .restricted) }

    var body: some View {
        NavigationStack {
            List {
                if needsICloud {
                    Section {
                        Label(tr("Sign in to iCloud in Settings to use groups. Your own habits still work."), systemImage: "icloud.slash")
                            .font(.callout)
                    }
                }
                if let error = model.sharingError {
                    Section { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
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
                if model.cloudEnabled {
                    Menu {
                        Button(tr("New group"), systemImage: "plus") { showingNew = true }
                        Button(tr("Join a group"), systemImage: "link") { showingJoin = true }
                            .disabled(!model.canShare)
                    } label: { Image(systemName: "plus") }
                        .accessibilityLabel(tr("New group"))
                } else {
                    Button { showingNew = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel(tr("New group"))
                }
            }
            .sheet(isPresented: $showingJoin) { JoinGroupSheet() }
        }
    }
}

/// Paste the link someone sent. (Tapping the link in Messages does the same through iOS.)
struct JoinGroupSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(tr("Paste the link you were sent")) {
                    TextField(tr("Link"), text: $link).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(tr("Paste from clipboard")) { link = UIPasteboard.general.string ?? "" }
                }
                Section {
                    Button(tr("Join")) {
                        Task { if await model.joinGroup(link: link) != nil { dismiss() } }
                    }
                    .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || model.sharingBusy)
                }
                if let error = model.sharingError { Section { Text(error).foregroundStyle(.orange) } }
            }
            .navigationTitle(tr("Join a group"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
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
                if group.remote?.role == .joiner {
                    Text(group.remote?.joinState == .declined ? tr("Not accepted") : tr("Waiting to be let in"))
                        .font(.caption).foregroundStyle(.secondary)
                } else if group.remote?.endedReason != nil {
                    Text(group.remote?.endedReason == .removed ? SharingTexts.removedNotice : SharingTexts.endedNotice)
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(tr("\(group.members.filter { $0.state == .approved && $0.leftDay == nil }.count) people"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if group.remote?.role != .joiner { Text(verbatim: "🔥 \(model.flameStatus(group).flame)").font(.title3.bold()) }
        }
    }
}

struct GroupDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let groupID: FriendGroup.ID
    @State private var pretendName = ""
    @State private var inviteURL: URL?
    @State private var confirmLeave = false
    @State private var confirmEnd = false
    @State private var removing: Membership?
    @State private var pendingRemovals: Set<UUID> = []

    var body: some View {
        if let group = model.group(groupID) {
            if group.remote?.role == .joiner {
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
        let remote = group.remote
        let isOwner = remote?.role == .owner
        let ended = remote?.endedReason
        List {
            if let ended {
                Section {
                    Label(ended == .removed ? SharingTexts.removedNotice : SharingTexts.endedNotice, systemImage: "info.circle")
                    Button(SharingTexts.forgetButton, role: .destructive) {
                        Task { await model.forgetGroup(groupID); dismiss() }
                    }
                }
            }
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
            if !pending.isEmpty && ended == nil {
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

            let exceptions = model.pendingExceptions(for: group)
            if !exceptions.isEmpty && ended == nil {
                Section(tr("Exception requests")) {
                    ForEach(exceptions) { e in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "\(e.reason.icon)  \(reasonWord(e.reason))").font(.headline)
                            // The group sees only the reason and word, never the note, unless the member chose to share it.
                            if e.shareNote && !e.note.isEmpty {
                                Text(verbatim: e.note).font(.caption).foregroundStyle(.secondary)
                            }
                            HStack {
                                Spacer()
                                Button(tr("Decline")) { model.answerException(e.id, approve: false) }
                                    .buttonStyle(.bordered)
                                Button(tr("Approve")) { model.answerException(e.id, approve: true) }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }
            }

            Section {
                ForEach(Array(model.leaderboard(group).enumerated()), id: \.element.id) { rank, row in
                    MemberRow(group: group, rank: rank, row: row)
                        .swipeActions {
                            if isOwner && !row.member.isMe && ended == nil {
                                Button(SharingTexts.removeButton, role: .destructive) { removing = row.member }
                            }
                        }
                }
                ForEach(group.members.filter { pendingRemovals.contains($0.memberID) }) { m in
                    Label(tr("\(m.displayName): removal pending"), systemImage: "hourglass").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text(tr("Members"))
            } footer: {
                if group.isDemo { Text(tr("Demo group: these people are pretend and stay on this phone.")) }
                if group.isDemo || group.remote == nil { Text(tr("Tap an emoji to check in for that person today.")) }
            }

            if ended == nil {
                MyLinksSection(group: group)
                sharingSection(group, isOwner: isOwner)
            }

            if let goal = group.suggestedGoal, ended == nil,
               !model.data.habits.contains(where: { $0.name == goal.name && model.isLinked(group: group, habit: $0.id) }) {
                Section(tr("Suggested goal")) {
                    Button(tr("Add “\(goal.name)” to my habits")) { model.addSuggestedHabit(group: group.id) }
                }
            }

            if remote != nil && ended == nil {
                Section {
                    Button(SharingTexts.leaveTitle.replacingOccurrences(of: "?", with: ""), role: .destructive) { confirmLeave = true }
                    if isOwner { Button(SharingTexts.endTitle, role: .destructive) { confirmEnd = true } }
                }
            }
        }
        .navigationTitle(Text(verbatim: "\(group.emoji) \(group.name)"))
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(SharingTexts.leaveTitle, isPresented: $confirmLeave, titleVisibility: .visible) {
            Button(SharingTexts.leaveButton, role: .destructive) { Task { await model.leaveGroup(groupID); dismiss() } }
        } message: {
            Text(SharingTexts.leaveMessage + (isOwner ? "\n" + SharingTexts.leaveOwnerNote : ""))
        }
        .confirmationDialog(SharingTexts.endTitle, isPresented: $confirmEnd, titleVisibility: .visible) {
            Button(SharingTexts.endTitle, role: .destructive) { Task { await model.endGroup(groupID) } }
        } message: { Text(SharingTexts.endMessage) }
        .confirmationDialog(removing.map { SharingTexts.removeTitle($0.displayName) } ?? "", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button(SharingTexts.removeButton, role: .destructive) {
                if let user = removing?.userID { Task { await model.removeMember(group: groupID, user: user) } }
                removing = nil
            }
        } message: { Text(SharingTexts.removeMessage) }
        .task(id: group.remote?.roster) { await loadPendingRemovals(group) }
    }

    @ViewBuilder private func sharingSection(_ group: FriendGroup, isOwner: Bool) -> some View {
        if group.remote == nil {
            if model.cloudEnabled {
                Section {
                    Button(tr("Make this a real group")) { Task { await model.shareGroup(groupID) } }
                        .disabled(!model.canShare || model.sharingBusy)
                } footer: {
                    Text(tr("Real groups use iCloud. Pretend people are removed."))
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
        } else if isOwner {
            Section {
                Button(tr("Invite someone")) { Task { inviteURL = await model.inviteLink(groupID) } }
                    .disabled(model.sharingBusy)
                if let inviteURL {
                    ShareLink(item: inviteURL, message: Text(tr("Join my group in Fun Streak"))) {
                        Label(tr("Send the link"), systemImage: "square.and.arrow.up")
                    }
                }
            } footer: {
                Text(tr("Send this link to one person. It stops working after they ask to join."))
            }
        }
    }

    private func loadPendingRemovals(_ group: FriendGroup) async {
        guard let remote = group.remote, remote.role == .owner else { pendingRemovals = []; return }
        var result = Set<UUID>()
        for e in remote.roster where e.state == .removed {
            if await model.isRemovalPending(group: groupID, user: e.userID) { result.insert(UserKey.uuid(e.userID)) }
        }
        pendingRemovals = result
    }

    private func names(_ ids: [UUID], in group: FriendGroup) -> String {
        ids.compactMap { id in group.members.first { $0.memberID == id }?.displayName }.joined(separator: ", ")
    }

    private func reasonWord(_ r: ExceptionReason) -> String {
        switch r {
        case .vacation: tr("Vacation")
        case .emergency: tr("Emergency")
        case .sick: tr("Sick")
        case .other: tr("Other")
        }
    }
}

/// What a joiner sees before someone lets them in (D2): only the name and how many people are in it.
struct PendingGroupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: FriendGroup

    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: group.emoji).font(.system(size: 72))
            Text(verbatim: group.name).font(.title.bold())
            if group.remote?.joinState == .declined {
                Label(tr("The group did not let you in."), systemImage: "xmark.circle").multilineTextAlignment(.center)
            } else {
                Label(tr("Waiting for someone in the group to let you in."), systemImage: "hourglass").multilineTextAlignment(.center)
            }
            Button(group.remote?.joinState == .declined ? SharingTexts.forgetButton : tr("Cancel request"), role: .destructive) {
                Task { await model.leaveGroup(group.id); dismiss() }
            }
            .buttonStyle(.bordered)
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

    /// Only my own check-ins, and pretend people's, can be tapped. Real people check in on their own phone.
    private func chip(_ link: GroupLink) -> some View {
        let state = model.chipState(habit: link.habitID, member: row.member.memberID, sleep: link.isSleep)
        let emoji = link.emoji ?? model.habit(link.habitID)?.emoji ?? "⭐️"
        let habitName = link.name ?? model.habit(link.habitID)?.name ?? ""
        let mark: String = switch state { case .done: "✓"; case .waiting: "🌙"; case .failed: "✗"; case .notYet: "" }
        let label: String = switch state {
        case .done: tr("Done"); case .waiting: tr("Waiting"); case .failed: tr("Missed"); case .notYet: tr("Not yet")
        }
        let tappable = row.member.isMe || row.member.isDemo
        return Button {
            withAnimation { model.toggleToday(habit: link.habitID, member: row.member.memberID) }
        } label: {
            Text(verbatim: "\(emoji)\(mark)")
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(state == .done ? Color.green.opacity(0.25) : state == .failed ? Color.red.opacity(0.2) : Color.gray.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .disabled(!tappable)
        .accessibilityLabel(Text(verbatim: "\(row.member.displayName), \(habitName)"))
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
