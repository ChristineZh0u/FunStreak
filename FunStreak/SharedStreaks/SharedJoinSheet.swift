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
    /// Why an invite could not start: the friendly line, and (for a real failure) the facts for "Copy details".
    struct InviteProblem: Equatable {
        var message: String
        /// One line under the message, e.g. "step: create zone · CKError 15 serverRejectedRequest".
        var cause: String? = nil
        /// The plain-text report "Copy details" copies. No names, emails or phone numbers.
        var details: String? = nil
    }
    enum InviteStart { case sheet(SharingContext), link(JoinLink), problem(InviteProblem) }

    static func inviteProblem(_ error: Error) -> InviteProblem {
        InviteProblem(message: message(for: error), cause: CloudErrorReport.oneLine(error),
                      details: CloudErrorReport.text(error, build: CloudErrorReport.appBuild))
    }

    /// What "Invite people" does: Apple's sheet when iCloud works, else a message to show. Never nothing.
    @MainActor
    func startInvite(sharedStreak id: UUID) async -> InviteStart {
        await refreshCloudStatus()
        guard canShare else { return .problem(InviteProblem(message: SharingTexts.inviteNeedsICloud)) }
        sharingError = nil
        // Old CKShare streaks keep Apple's sheet; everything else uses a public-DB invite link (Plan B).
        if sharedStreak(id)?.cloud == nil, publicSync != nil {
            do { return .link(try await publicInviteLink(id)) } catch { return .problem(Self.inviteProblem(error)) }
        }
        do { return .sheet(try await sharingContext(sharedStreak: id)) } catch { return .problem(Self.inviteProblem(error)) }
    }

    /// The hub's share for Apple's sharing sheet: puts the streak into iCloud first if needed. Each failure names its step.
    @MainActor
    func sharingContext(sharedStreak id: UUID) async throws -> SharingContext {
        guard let shared = sharedSharing else { throw StepFailure(step: .account, error: BackendError.notSignedIn) }
        if sharedStreak(id)?.cloud == nil { try await withSharingGate { try await shared.share(id) } }
        guard let s = sharedStreak(id), let c = s.cloud else { throw StepFailure(step: .saveHubRecords, error: SharingError.notShared) }
        guard c.isOwner else { throw StepFailure(step: .fetchShare, error: SharingError.notOwner) }
        guard let ck = backend as? CloudKitBackend else {
            throw StepFailure(step: .fetchShare, error: BackendError.other("not CloudKit (test backend)"))
        }
        let (share, container) = try await cloudStep(.fetchShare) { try await ck.sharingContext(for: c.hubZone) }
        return SharingContext(share: share, container: container, title: s.goal.name)
    }
}
