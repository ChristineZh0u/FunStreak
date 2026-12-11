import SwiftUI

extension AppModel {
    /// Can this habit be turned into a shared streak (not a Screen Time limit habit, a schedule shared streaks support)?
    func canInviteFriends(habit id: Habit.ID) -> Bool {
        guard let h = habit(id) else { return false }
        return Self.canShare(h.schedule, limit: h.screenLimit != nil)
    }

    /// People other than me in the shared streak this habit is linked to (0 when it is not shared).
    func sharedWithCount(habit id: Habit.ID) -> Int? {
        guard let s = sharedStreak(linkedTo: id) else { return nil }
        return s.members.filter { $0.memberID != AppData.meID && $0.leftDay == nil }.count
    }

    /// Step 1 of "Invite friends": the shared streak of this habit, made now from its name, emoji and schedule when it has
    /// none. The habit, its streak and its history are not touched; "Together" starts today. Nil when it cannot be shared.
    @discardableResult
    func sharedStreakForInvite(habit id: Habit.ID) -> SharedStreak? {
        if let existing = sharedStreak(linkedTo: id) { return existing }
        return createSharedStreak(habit: id, startDay: todayKey)
    }
}

/// "Invite friends" in one place: asks for a name when there is none, checks iCloud BEFORE anything is made (so a failed
/// invite leaves no half-made shared streak), makes the shared streak, then shows the invite sheet. Put on a screen with
/// `.inviteFriendsFlow(habit:start:)` and flip `start` from any button or menu.
private struct InviteFriendsFlow: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let habit: Habit.ID
    @Binding var start: Bool
    @State private var askName = false
    @State private var link: InviteLinkItem?
    @State private var linkName = ""
    @State private var linkStreak: UUID?
    @State private var problem: AppModel.InviteProblem?

    func body(content: Content) -> some View {
        content
            .onChange(of: start) { _, go in
                guard go else { return }
                start = false
                begin()
            }
            .sheet(isPresented: $askName) { NameSheet { begin() }.environmentObject(model) }
            .sheet(item: $link, onDismiss: { model.presentPendingNotifyPrompt() }) { item in
                InviteLinkSheet(name: linkName, link: item.link, streakID: linkStreak).environmentObject(model)
            }
            .alert(SharingTexts.inviteFailedTitle, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                if let details = problem?.details {
                    Button(SharingTexts.copyDetails) { UIPasteboard.general.string = details; problem = nil }
                }
                Button(tr("OK"), role: .cancel) { problem = nil }
            } message: {
                Text(verbatim: [problem?.message, problem?.cause].compactMap { $0 }.joined(separator: "\n\n"))
            }
    }

    private func begin() {
        // Other people see my name, so a valid one comes first.
        guard model.nameReady else { askName = true; return }
        Task { @MainActor in
            await model.refreshCloudStatus()
            guard model.canShare, model.publicSync != nil else {
                problem = AppModel.InviteProblem(message: SharingTexts.inviteNeedsICloud); return
            }
            guard let s = model.sharedStreakForInvite(habit: habit) else {
                problem = AppModel.InviteProblem(message: tr("This habit can't be shared.")); return
            }
            if let pub = s.pub, !pub.isOwner {                                  // only the owner hands out the link
                problem = AppModel.InviteProblem(message: tr("Only the owner can do this.")); return
            }
            switch await model.startInvite(sharedStreak: s.id) {
            case .problem(let p): problem = p
            case .link(let l):
                linkName = s.goal.name
                linkStreak = s.id
                link = InviteLinkItem(link: l)
            }
        }
    }
}

extension View {
    func inviteFriendsFlow(habit: Habit.ID, start: Binding<Bool>) -> some View {
        modifier(InviteFriendsFlow(habit: habit, start: start))
    }
}

/// On the habit screen: "Invite friends" for a habit on its own, or "Shared with N" and "Invite more" for one already shared.
/// Nothing for a Screen Time limit habit or a schedule shared streaks do not support.
struct InviteFriendsRow: View {
    @EnvironmentObject private var model: AppModel
    let habitID: Habit.ID
    @State private var start = false

    var body: some View {
        Group {
            if model.canInviteFriends(habit: habitID) {
                if let n = model.sharedWithCount(habit: habitID) {
                    VStack(spacing: Theme.Space.s) {
                        Text(verbatim: tr("Shared with \(String(n))")).font(.headline).foregroundStyle(Theme.text)
                            .accessibilityIdentifier("shared-with")
                        if model.sharedStreak(linkedTo: habitID)?.pub?.isOwner != false {
                            Button(tr("Invite more")) { start = true }
                                .buttonStyle(.campfireSecondary).accessibilityIdentifier("invite-friends")
                        }
                    }
                } else {
                    Button(tr("Invite friends")) { start = true }
                        .buttonStyle(.campfireSecondary).accessibilityIdentifier("invite-friends")
                }
            }
        }
        .padding(.horizontal, 24)
        .inviteFriendsFlow(habit: habitID, start: $start)
    }
}
