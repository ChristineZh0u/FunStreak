import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Plan B P5 screens (campfire Theme, en + zh-Hans): the invite link, joining, and pasting a link.

struct InviteLinkItem: Identifiable {
    let id = UUID()
    let link: JoinLink
}

/// Owner: the invite message with its link. Share it with any app, or copy just the link (D2: funstreak:// only).
struct InviteLinkSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    let name: String
    @State var link: JoinLink
    /// The streak, for "Reset invite link" (P6). Nil hides the button.
    var streakID: UUID? = nil
    @State private var copied = false
    @State private var confirmReset = false
    @State private var resetting = false
    @State private var resetFailed: String?

    private var message: String { AppModel.inviteMessage(name: name, link: link) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    SheetHeader(title: tr("Invite people"),
                                subtitle: tr("Anyone with this link can ask to join. You say Yes or No to each person."))
                    CampfireCard {
                        Text(verbatim: message).font(Theme.Font.body).foregroundStyle(Theme.text).textSelection(.enabled)
                    }
                    ShareLink(item: message) { Label(tr("Share invite"), systemImage: "square.and.arrow.up").frame(maxWidth: .infinity) }
                        .buttonStyle(.campfirePrimary)
                        .accessibilityIdentifier("invite-share")
                    Button {
                        // This device only, gone after 10 minutes: the link carries the invite secret (code review #9).
                        UIPasteboard.general.setItems([[UTType.plainText.identifier: link.url.absoluteString]],
                                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
                        copied = true
                    } label: {
                        Label(copied ? tr("Link copied") : tr("Copy invite link"), systemImage: copied ? "checkmark" : "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.campfireSecondary)
                    .accessibilityIdentifier("invite-copy")
                    Text(tr("If the link is not tappable in a chat app, they can copy it and use Settings > Paste invite link."))
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                    if streakID != nil {
                        HStack {
                            Text(tr("Invite link")).font(.footnote).foregroundStyle(Theme.textSecondary)
                            Spacer()
                            if resetting { ProgressView().controlSize(.small).accessibilityHidden(true) }
                            MoreMenu(identifier: "invite-more") {
                                Button(tr("Reset invite link"), systemImage: "arrow.triangle.2.circlepath", role: .destructive) { confirmReset = true }
                                    .accessibilityIdentifier("invite-reset")
                            }
                            .disabled(resetting)
                        }
                        if let resetFailed {
                            Text(verbatim: resetFailed).font(.footnote).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                .padding(Theme.Space.xl)
            }
            .background(Theme.page.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
            .confirmationDialog(tr("Reset the invite link?"), isPresented: $confirmReset, titleVisibility: .visible) {
                Button(tr("Reset link"), role: .destructive) { reset() }
                Button(tr("Cancel"), role: .cancel) {}
            } message: {
                Text(tr("The old link stops working. People already in stay in. Anyone still waiting with the old link has to ask again."))
            }
        }
        .presentationDetents([.large])
    }

    private func reset() {
        guard let streakID else { return }
        resetting = true
        Task {
            defer { resetting = false }
            if let new = await model.resetPublicInviteLink(streakID) {
                link = new
                copied = false
                resetFailed = nil
            } else {
                resetFailed = model.sharingError ?? tr("Could not reset the link. Try again.")
            }
        }
    }
}

/// "Join Read Together?": only what the owner put in the invite, the habit to count, then "Ask to join". Nothing of
/// the streak is readable until the owner says Yes.
struct PublicJoinSheet: View {
    @EnvironmentObject private var model: AppModel
    let pending: PendingPublicJoin
    @State private var choice: Habit.ID?
    @State private var makeNew = false
    @State private var working = false
    @State private var name = ""
    @State private var myTarget: Int?

    /// A valid name is needed before the request goes out (other people see it); asked here only if it is not set yet.
    private var nameOK: Bool { model.nameReady || NameRule.check(name) != nil }

    private var compatible: [Habit] { model.data.habits.filter { SharedStreakPeriods.isCompatible($0, pending.goal) } }
    /// My habits that cannot count here (another schedule; limit habits stay personal): shown, not pickable, with the reason.
    private var other: [Habit] { model.data.habits.filter { $0.screenLimit == nil && !SharedStreakPeriods.isCompatible($0, pending.goal) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SheetHeader(title: "\(pending.goal.emoji) \(pending.goal.name)", subtitle: pending.goal.schedule.summary)
                    Text(tr("From \(pending.ownerName). They say Yes or No before you are in."))
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                    Text(pending.goal.usesMajority
                         ? tr("Everyone keeps their own streak. The group streak grows when more than half of you meet your own target.")
                         : tr("Everyone keeps their own streak. Together starts at 0 and counts the periods you all complete."))
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                }
                .campfireRow()
                if !model.nameReady {
                    Section { NameField(name: $name) }.campfireRow()
                }
                Section(tr("Count my check-ins from")) {
                    ForEach(compatible) { h in
                        // A habit already in another group may count here too: one check-in counts for each group.
                        let groups = model.sharedStreaks(linkedTo: h.id).map(\.goal.name)
                        Button { choice = h.id; makeNew = false } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(verbatim: "\(h.emoji) \(h.name)").foregroundStyle(Theme.text)
                                    Spacer()
                                    if !makeNew && choice == h.id { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                                }
                                if !groups.isEmpty {
                                    Text(tr("Also in \(ListFormatter.localizedString(byJoining: groups)). One check-in counts for each."))
                                        .font(.caption).foregroundStyle(Theme.textSecondary)
                                }
                            }
                        }
                        .accessibilityAddTraits(!makeNew && choice == h.id ? .isSelected : [])
                    }
                    ForEach(other) { h in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(h.emoji) \(h.name)").foregroundStyle(Theme.textSecondary)
                            Text(tr("This habit has a different schedule. Make a new habit for this group.")).font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("join-incompatible")
                    }
                    Button { makeNew = true } label: {
                        HStack {
                            Text(tr("A new habit")).foregroundStyle(Theme.text)
                            Spacer()
                            if makeNew { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                    .accessibilityAddTraits(makeNew ? .isSelected : [])
                    .accessibilityIdentifier("join-new-habit")
                    // D7: my own count for a new habit on a weekly goal (a linked habit keeps its own).
                    if makeNew, pending.goal.usesMajority, case .timesPerPeriod(let per, let n) = pending.goal.schedule {
                        Stepper(value: Binding(get: { myTarget ?? n }, set: { myTarget = $0 }), in: 1...Schedule.maxTimes(per)) {
                            Text(tr("My target: \(String(myTarget ?? n)) per \(per == .week ? tr("week") : tr("period"))"))
                        }
                        .accessibilityIdentifier("join-my-target")
                    }
                }
                .campfireRow()
                if let problem = model.joinError {
                    Section {
                        Text(verbatim: problem).font(.footnote).foregroundStyle(Theme.text)
                            .accessibilityIdentifier("join-error")
                        Button(tr("Send report")) { model.showDebugReport = true }
                            .accessibilityIdentifier("join-send-report")
                    } header: { Text(tr("Could not join")) }
                    .campfireRow()
                }
                Section {
                    AsyncButton(model.joinError == nil ? tr("Ask to join") : tr("Try again")) {
                        model.joinError = nil
                        if !model.nameReady { guard model.setDisplayName(name) else { return } }
                        working = true
                        await model.finishPublicJoin(linking: makeNew ? nil : choice, myTarget: makeNew ? myTarget : nil)
                        working = false
                    }
                    .buttonStyle(.campfirePrimary)
                    .disabled(working || !nameOK || (!makeNew && choice == nil))
                    .accessibilityIdentifier("public-join")
                }
                .listRowBackground(Color.clear)
            }
            .campfireScreen()
            .navigationTitle(tr("Join?"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { model.pendingPublicJoin = nil } } }
            .sheet(isPresented: $model.showDebugReport) { DebugReportSheet().environmentObject(model) }
            .onAppear {
                model.joinError = nil
                // "A new habit" is chosen every time; the best matching habit is kept ready for one tap.
                choice = SharedStreakPeriods.defaultLink(habits: model.data.habits, goal: pending.goal)?.id
                makeNew = true
            }
        }
    }
}

/// Settings: paste an invite (the whole message is fine), for chat apps that do not make funstreak:// tappable.
struct PasteInviteSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var typed = ""

    var body: some View {
        Section {
            PasteButton(payloadType: String.self) { strings in
                guard let text = strings.first else { return }
                Task { @MainActor in await model.openPastedInvite(text) }
            }
            .accessibilityIdentifier("paste-invite")
            TextField(tr("Or paste the link here"), text: $typed)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .foregroundStyle(Theme.text)
                .accessibilityIdentifier("paste-invite-field")
                .onSubmit { let t = typed; typed = ""; Task { await model.openPastedInvite(t) } }
        } header: {
            Text(tr("Paste invite link")).foregroundStyle(Theme.textSecondary)
        } footer: {
            Text(tr("Got an invite to a shared streak? Paste the message or the link.")).foregroundStyle(Theme.textSecondary)
        }
        .campfireRow()
    }
}
