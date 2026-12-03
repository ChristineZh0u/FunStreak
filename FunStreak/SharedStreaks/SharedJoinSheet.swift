import SwiftUI

/// "Join Gym Together?": pick the habit to link (the one matching habit by default, so a long personal streak keeps
/// counting as yours), or make a new habit from the goal (§15 #10).
struct SharedJoinSheet: View {
    @EnvironmentObject private var model: AppModel
    let pending: PendingSharedJoin
    @State private var choice: Habit.ID?
    @State private var makeNew = false

    private var compatible: [Habit] { model.data.habits.filter { SharedStreakPeriods.isCompatible($0, pending.goal) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SheetHeader(title: "\(pending.goal.emoji) \(pending.goal.name)", subtitle: pending.goal.schedule.summary)
                    Text(tr("Everyone keeps their own streak. Together starts at 0 and counts the periods you all complete."))
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                }
                .campfireRow()
                Section(tr("Count my check-ins from")) {
                    ForEach(compatible) { h in
                        Button { choice = h.id; makeNew = false } label: {
                            HStack {
                                Text(verbatim: "\(h.emoji) \(h.name)").foregroundStyle(Theme.text)
                                Spacer()
                                if !makeNew && choice == h.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                    Button { makeNew = true } label: {
                        HStack {
                            Text(tr("A new habit")).foregroundStyle(Theme.text)
                            Spacer()
                            if makeNew { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                }
                .campfireRow()
                Section {
                    Button(tr("Join")) { Task { await model.finishSharedJoin(linking: makeNew ? nil : choice) } }
                        .buttonStyle(.campfirePrimary)
                        .disabled(!makeNew && choice == nil)
                        .accessibilityIdentifier("shared-join")
                }
                .listRowBackground(Color.clear)
            }
            .campfireScreen()
            .navigationTitle(tr("Join?"))
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()                  // Cancel gives the invitation back; a swipe would not
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { Task { await model.cancelSharedJoin() } } } }
            .onAppear {
                choice = SharedStreakPeriods.defaultLink(habits: model.data.habits, goal: pending.goal)?.id
                makeNew = compatible.isEmpty
            }
        }
    }
}

extension AppModel {
    enum InviteStart { case sheet(SharingContext), problem(String) }

    /// What "Invite people" does: Apple's sheet when iCloud works, else a message to show. Never nothing.
    @MainActor
    func startInvite(sharedStreak id: UUID) async -> InviteStart {
        await refreshCloudStatus()
        guard canShare else { return .problem(SharingTexts.inviteNeedsICloud) }
        sharingError = nil
        if let ctx = await sharingContext(sharedStreak: id) { return .sheet(ctx) }
        return .problem(sharingError ?? Self.message(for: BackendError.other("no share")))
    }

    /// The hub's share for Apple's sharing sheet. Nil without real iCloud.
    @MainActor
    func sharingContext(sharedStreak id: UUID) async -> SharingContext? {
        if sharedStreak(id)?.cloud == nil { await shareSharedStreak(id) }
        guard let s = sharedStreak(id), let c = s.cloud, c.isOwner, let ck = backend as? CloudKitBackend else { return nil }
        do {
            let (share, container) = try await ck.sharingContext(for: c.hubZone)
            return SharingContext(share: share, container: container, title: s.goal.name)
        } catch {
            sharingError = Self.message(for: error)
            return nil
        }
    }
}
