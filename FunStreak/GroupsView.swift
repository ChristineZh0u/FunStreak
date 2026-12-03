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

/// Every group, pushed from Today ("See all groups"). Swipe a row to leave or delete it.
struct GroupsListView: View {
    @EnvironmentObject private var model: AppModel
    /// The group a swipe asked about; the dialog is up while it is set.
    @State private var confirming: FriendGroup?

    /// What a swipe does to this group: the first of its actions (Delete when I am alone, else Leave, or Remove
    /// from this phone once it ended), the same rule as the group screen.
    private func action(for g: FriendGroup) -> GroupAction {
        let others = g.members.filter { !$0.isMe && $0.state == .approved && $0.leftDay == nil && !$0.isDemo }.count
        return GroupActions.buttons(role: g.remote?.role, acceptedOthers: others, pendingInvites: g.remote?.invitedNames?.count ?? 0,
                                    ended: g.remote?.endedReason != nil).first ?? .delete
    }

    private func question(for g: FriendGroup) -> String {
        switch action(for: g) {
        case .delete: SharingTexts.deleteQuestion(g.name)
        case .leave, .end: SharingTexts.leaveQuestion(g.name)
        case .removeFromPhone: SharingTexts.forgetQuestion(g.name)
        }
    }

    @MainActor private func act(on g: FriendGroup) async {
        switch action(for: g) {
        case .delete: await model.deleteGroupNow(g.id)
        case .leave, .end: await model.leaveGroup(g.id)
        case .removeFromPhone: await model.forgetGroup(g.id)
        }
    }

    /// iCloud is needed for real groups, not for my own habits.
    private var needsICloud: Bool { model.cloudEnabled && (model.cloudStatus == .noAccount || model.cloudStatus == .restricted) }

    var body: some View {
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
                    NavigationLink(value: TodayRoute.group(group.id)) { GroupRow(group: group) }
                }
                // A swipe only asks; nothing is deleted or left until the person says Yes.
                .onDelete { offsets in confirming = offsets.first.map { model.data.groups[$0] } }
            }
        }
        .navigationTitle(tr("Groups"))
        .alert(confirming.map { question(for: $0) } ?? "", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button(SharingTexts.yes, role: .destructive) {
                if let g = confirming { Task { await act(on: g) } }
                confirming = nil
            }
            Button(SharingTexts.no, role: .cancel) { confirming = nil }
        }
        .toolbar {
            // To join a group, someone invites you: tapping their invitation opens the app (no paste-a-link field).
            NavigationLink(value: TodayRoute.newGroup) { Image(systemName: "plus") }
                .accessibilityLabel(tr("New group"))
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
                    Text(group.remote?.joinState == .declined ? tr("Invitation removed") : tr("Joining…"))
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
    @State private var sharingSheet: SharingContext?
    @State private var confirmLeave = false
    @State private var confirmEnd = false
    @State private var confirmDelete = false
    @State private var confirmForget = false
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

            // Pretend (local) groups only. Real groups have no approval step: being invited is the approval.
            let pending = group.members.filter { $0.state == .pending && $0.isDemo }
            if !pending.isEmpty && ended == nil && group.remote == nil {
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
                // On the hub share but not in yet. Just names, no ranking.
                ForEach(remote?.invitedNames ?? [], id: \.self) { name in
                    Label(name.isEmpty ? tr("Invited, not joined yet") : tr("\(name): invited, not joined yet"),
                          systemImage: "envelope").font(.caption).foregroundStyle(.secondary)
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

            Section {
                ForEach(actions(group), id: \.self) { action in
                    switch action {
                    case .delete:
                        Button(SharingTexts.deleteTitle, role: .destructive) { confirmDelete = true }
                    case .leave:
                        Button(SharingTexts.leaveTitle.replacingOccurrences(of: "?", with: ""), role: .destructive) { confirmLeave = true }
                    case .end:
                        Button(SharingTexts.endTitle, role: .destructive) { confirmEnd = true }
                    case .removeFromPhone:
                        Button(SharingTexts.forgetButton, role: .destructive) { confirmForget = true }
                    }
                }
            }
        }
        .navigationTitle(Text(verbatim: "\(group.emoji) \(group.name)"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(SharingTexts.leaveQuestion(group.name), isPresented: $confirmLeave) {
            Button(SharingTexts.yes, role: .destructive) { Task { await model.leaveGroup(groupID); dismiss() } }
            Button(SharingTexts.no, role: .cancel) {}
        } message: {
            if isOwner { Text(SharingTexts.leaveOwnerNote) }
        }
        .alert(SharingTexts.deleteQuestion(group.name), isPresented: $confirmDelete) {
            Button(SharingTexts.yes, role: .destructive) { Task { await model.deleteGroupNow(groupID); dismiss() } }
            Button(SharingTexts.no, role: .cancel) {}
        }
        .alert(SharingTexts.endQuestion(group.name), isPresented: $confirmEnd) {
            Button(SharingTexts.yes, role: .destructive) { Task { await model.endGroup(groupID) } }
            Button(SharingTexts.no, role: .cancel) {}
        }
        .alert(SharingTexts.forgetQuestion(group.name), isPresented: $confirmForget) {
            Button(SharingTexts.yes, role: .destructive) { Task { await model.forgetGroup(groupID); dismiss() } }
            Button(SharingTexts.no, role: .cancel) {}
        }
        .confirmationDialog(removing.map { SharingTexts.removeTitle($0.displayName) } ?? "", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button(SharingTexts.removeButton, role: .destructive) {
                if let user = removing?.userID { Task { await model.removeMember(group: groupID, user: user) } }
                removing = nil
            }
        } message: { Text(SharingTexts.removeMessage) }
        .task(id: group.remote?.roster) { await loadPendingRemovals(group) }
        .sheet(item: $sharingSheet, onDismiss: { Task { await model.syncGroups(force: true) } }) { ctx in
            CloudSharingSheet(share: ctx.share, container: ctx.container, title: ctx.title) { }
                .ignoresSafeArea()
        }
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
            let full = (group.remote?.roster.filter { $0.state == .approved || $0.state == .pending }.count ?? 0) >= GroupSharing.maxMembers
            Section {
                Button(tr("Invite people"), systemImage: "person.badge.plus") {
                    Task { sharingSheet = await model.sharingContext(group: groupID) }
                }
                .disabled(!model.canShare || model.sharingBusy || full)
            } footer: {
                if !model.canShare { Text(tr("Inviting people needs iCloud. Sign in to iCloud in Settings.")) }
                else if full { Text(tr("A group can have up to 20 people.")) }
                else { Text(tr("Only people you invite can join. A forwarded link does not work for anyone else.")) }
            }
        } else {
            Section {
                ShareLink(item: tr("Can you invite someone to our Fun Streak group “\(group.name)”? Only the owner can invite people.")) {
                    Label(tr("Ask the owner to invite someone"), systemImage: "bubble.left")
                }
            }
        }
    }

    /// The leave / delete buttons for this group (the rule lives in `GroupActions`).
    private func actions(_ group: FriendGroup) -> [GroupAction] {
        let others = group.members.filter { !$0.isMe && $0.state == .approved && $0.leftDay == nil && !$0.isDemo }.count
        let pending = (group.remote?.invitedNames?.count ?? 0)
        return GroupActions.buttons(role: group.remote?.role, acceptedOthers: others, pendingInvites: pending,
                                    ended: group.remote?.endedReason != nil)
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

/// What an invitee sees in the moment between accepting and the owner's phone setting them up (§19).
struct PendingGroupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let group: FriendGroup

    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: group.emoji).font(.system(size: 72))
            Text(verbatim: group.name).font(.title.bold())
            if group.remote?.joinState == .declined {
                Label(tr("The owner removed your invitation."), systemImage: "xmark.circle").multilineTextAlignment(.center)
            } else {
                Label(tr("Joining the group. This finishes when the owner's phone is online."), systemImage: "hourglass").multilineTextAlignment(.center)
            }
            Button(group.remote?.joinState == .declined ? SharingTexts.forgetButton : tr("Cancel"), role: .destructive) {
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

    /// Allowed rule times: 21:00 to 03:00, every 30 minutes.
    private static let ruleTimes = (0...12).map { (21 * 60 + $0 * 30) % (24 * 60) }

    var body: some View {
        Form {
            Section(tr("Group name")) { TextField(tr("Family"), text: $name) }
            Section(tr("Emoji")) { EmojiPickerRow(emoji: $emoji) }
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
