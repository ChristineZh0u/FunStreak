import SwiftUI
import UIKit

/// "Week 9 Together" / "Day 13 Together".
func togetherMoment(_ value: Int, _ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("Day \(value) Together")
    case .week: return tr("Week \(value) Together")
    case .month: return tr("Month \(value) Together")
    case .year: return tr("Year \(value) Together")
    }
}

/// The shared streak's own screen, in four labelled blocks so "our streak", "my streak", "my progress" and "others'
/// progress" are never mixed up (plan §7.4).
struct SharedStreakDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let streakID: UUID
    @State private var confirmDelete = false
    @State private var confirmLeave = false
    @State private var confirmEnd = false
    @State private var confirmForget = false
    @State private var pollReset = 0
    @State private var renaming = false
    @State private var editingMine: Habit?               // "Edit my habit": my own linked habit, pushed on this stack
    @State private var checkGate = TapGate()
    @State private var renameDraft = ""
    @State private var renameNotice: String?
    @State private var renameEmoji = ""
    @State private var changingHabit = false
    static let pollDelays: [Double] = [30, 120, 300]
    @State private var removing: SharedStreakMember?
    @State private var inviting = false
    @State private var inviteProblem: AppModel.InviteProblem?
    @State private var inviteLink: InviteLinkItem?
    @State private var askName = false
    @State private var confirmUndo = false
    @State private var undoHabit: Habit.ID?
    @State private var answering: PublicJoinRequest?
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 44

    var body: some View {
        Group {
            if let s = model.sharedStreak(streakID) {
                content(s, model.sharedStatus(s))
            } else {
                ContentUnavailableView(tr("Not found"), systemImage: "questionmark")
            }
        }
        .background(Theme.page.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) { SharedCompletionBanner() }
        .refreshable { model.pollRestart(); await model.checkForRequests() }
        // Errors from Yes/No, Leave, End, Remove and refresh show here, not only on the Feed (review 1.2).
        .safeAreaInset(edge: .top) {
            if let error = model.sharingError {
                HStack(alignment: .top, spacing: Theme.Space.s) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn).accessibilityHidden(true)
                    Text(verbatim: error).font(.footnote.weight(.semibold)).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                    Button { model.sharingError = nil } label: { Image(systemName: "xmark") }
                        .frame(width: 44, height: 44).accessibilityLabel(Text(tr("Dismiss")))
                }
                .padding(.horizontal, Theme.Space.l).background(Theme.card)
                .accessibilityIdentifier("sharing-error")
            }
        }
        .overlay(alignment: .top) {
            if model.sharingBusy {
                ProgressView().controlSize(.small).padding(6).background(Capsule().fill(.thinMaterial)).padding(.top, 6)
                    .accessibilityLabel(Text(tr("Sending"))).accessibilityIdentifier("sharing-busy")
            }
        }
        .onDisappear { model.sharingError = nil }
        // Push can be slow or lost: while this screen is open the model looks again (30 s, then 2 min, then 5 min).
        .task { await model.refreshNotifyStatus() }
        // Opening the page looks for the friends' newest check-ins now (their records by name), not only at the first poll: a sync
        // from less than 20 s ago is enough.
        .task { await model.syncOnOpen() }
        .onAppear { model.watchStart() }
        .onDisappear { model.watchStop() }
    }

    /// One plain line for the last check: when it ran, or that it failed. The details (counts, raw errors) are in the debug report.
    private func requestCheckSummary(_ c: RequestCheck) -> String {
        c.error == nil ? tr("Checked \(c.at.formatted(date: .omitted, time: .shortened))") : tr("Could not check. Pull down to try again.")
    }

    /// The joiner waiting for the owner's Yes: one clear card, nothing else (no progress, no people, no past periods).
    private func waitingCard(_ s: SharedStreak, _ pub: PublicShare) -> some View {
        let owner = s.members.first { $0.userID == pub.ownerUserID }?.name ?? pub.ownerName ?? tr("the owner")
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                block(tr("Your request")) {
                    Text(verbatim: "\(s.goal.emoji) \(s.goal.name)").font(.title2.weight(.bold)).foregroundStyle(Theme.text)
                    Text(tr("Waiting for \(owner) to say yes.")).font(.headline).foregroundStyle(Theme.text)
                        .accessibilityIdentifier("waiting-card")
                    Text(tr("You will get a notification when they answer.")).font(.subheadline).foregroundStyle(Theme.textSecondary)
                    NotifyOffLine()
                    AsyncButton(tr("Check for an answer")) { model.pollRestart(); await model.checkForRequests() }
                        .buttonStyle(.campfirePrimary)
                        .accessibilityIdentifier("check-answer")
                    if let c = pub.requestCheck {
                        Text(verbatim: requestCheckSummary(c)).font(.caption).foregroundStyle(c.error == nil ? Theme.textSecondary : Theme.warn)
                    }
                    HStack {
                        Spacer()
                        MoreMenu(identifier: "request-more") {
                            Button(tr("Cancel request"), systemImage: "xmark.circle", role: .destructive) { confirmForget = true }
                        }
                    }
                }
            }
            .padding(Theme.Space.l)
        }
        // The alert lives here: `fullContent` (where the other alerts sit) is not on screen while waiting.
        .alert(SharingTexts.forgetQuestion(s.goal.name), isPresented: $confirmForget) {
            Button(SharingTexts.yes, role: .destructive) { Task { await model.forgetSharedStreak(streakID); dismiss() } }
            Button(SharingTexts.no, role: .cancel) {}
        }
    }

    @ViewBuilder
    private func content(_ s: SharedStreak, _ st: SharedStreakStatus) -> some View {
        if let pub = s.pub, !pub.isOwner, pub.joinState == .requested { waitingCard(s, pub) } else { fullContent(s, st) }
    }

    private func fullContent(_ s: SharedStreak, _ st: SharedStreakStatus) -> some View {
        let card = TodayViewModel.sharedCard(s, st, streaks: model.memberStreaks(s), pending: model.memberPending(s), now: model.currentTime)
        let mine = s.members.last { $0.memberID == AppData.meID && $0.leftDay == nil }
        let myRow = st.currentPeriod?.progress.first { $0.memberID == AppData.meID }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.isMyHabitMissing(s) {
                    block(tr("Your habit")) {
                        Text(tr("Your habit for this was deleted. Link another one or leave.")).foregroundStyle(Theme.warn)
                        Button(tr("Choose a habit")) { changingHabit = true }.buttonStyle(.campfireSecondary)
                            .accessibilityIdentifier("change-my-habit")
                    }
                } else if let mine {
                    // One block, one streak with two numbers: mine and the one we have together.
                    block(tr("My progress")) {
                        // D8: my streak is the biggest number on the page.
                        Text(verbatim: "\(s.goal.emoji) \(streakPhrase(model.current(habit: mine.habitID), card.unit))")
                            .font(.system(size: heroSize, weight: .heavy, design: .rounded))
                            .minimumScaleFactor(0.6).lineLimit(2)
                            .foregroundStyle(Theme.text)
                            .accessibilityIdentifier("my-streak")
                        Text(verbatim: bestPhrase(model.best(habit: mine.habitID), card.unit)).font(.subheadline)
                            .foregroundStyle(Theme.textSecondary)
                        HStack {
                            if let myRow {
                                // "2/3" only for a target above 1 per period; for 1 the Completed button says it.
                                if myRow.state == .joining || myRow.target > 1 {
                                    Text(verbatim: myRow.state == .joining ? startsText(mine, s.goal) : "\(myRow.done)/\(myRow.target)")
                                        .font(.title3.monospacedDigit().weight(.semibold))
                                }
                            }
                            Spacer()
                            let doneToday = model.isCheckedInToday(habit: mine.habitID, member: AppData.meID)
                            Button(doneToday ? tr("Completed") : tr("Complete")) {
                                guard checkGate.accept() else { return }
                                if doneToday && model.hasPostToday(mine.habitID) { undoHabit = mine.habitID; confirmUndo = true } else { model.toggleToday(habit: mine.habitID) }
                            }
                                .buttonStyle(doneToday ? .campfireSecondary : .campfirePrimary)
                                .fixedSize()
                                .accessibilityLabel(Text(verbatim: "\(doneToday ? tr("Completed") : tr("Complete")), \(model.habit(mine.habitID)?.name ?? s.goal.name)"))
                                .accessibilityIdentifier("shared-checkin")
                        }
                        if model.checkInSendingSince != nil {
                            Label(tr("Sending to your group…"), systemImage: "arrow.up.circle").font(.footnote).foregroundStyle(Theme.textSecondary)
                                .accessibilityIdentifier("checkin-sending")
                        } else if let at = model.lastCheckInSentAt, model.currentTime.timeIntervalSince(at) < 30 {
                            Label(tr("Sent"), systemImage: "checkmark.circle").font(.footnote).foregroundStyle(Theme.accent)
                                .accessibilityIdentifier("checkin-sent")
                        }
                        // My own settings (name, emoji, sleep times, Screen Time apps) live in my habit; the days are shared.
                        if mine.habitID != SharedStreakSharing.noHabit, let myHabit = model.habit(mine.habitID) {
                            Button { editingMine = myHabit } label: { Label(tr("Edit my habit"), systemImage: "slider.horizontal.3") }
                                .buttonStyle(.campfireSecondary)
                                .accessibilityIdentifier("edit-my-habit")
                            if s.endedDay == nil {
                                Button { changingHabit = true } label: {
                                    Label(tr("Counts from: \(myHabit.name) · Change"), systemImage: "arrow.left.arrow.right")
                                        .font(.subheadline)
                                }
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("change-my-habit")
                            }
                            Text(tr("Your name, emoji and sleep times are yours. Days are shared with friends."))
                                .font(.footnote).foregroundStyle(Theme.textSecondary)
                        }
                        // P9: an optional photo for today's check-in (shared streaks on the public DB only).
                        if model.isCheckedInToday(habit: mine.habitID, member: AppData.meID) {
                            if let block = model.postBlock(s) { PostBlockLine(block: block) }
                            else if s.pub?.joinState == .joined, model.photosEnabled { PhotoProofControls(streak: s) }
                        }
                    }
                }
                block(tr("Group progress")) {
                    // D8: the group streak, current first, best second (💯 on exactly 100).
                    // The same flame as on the Groups card: 🔥, 💯 at exactly 100, nothing at 0 or while paused.
                    let groupPaused: Bool = { if case .active = st.state { return false }; if case .broken = st.state { return false }; return true }()
                    Text(verbatim: StreakMark.groupText(tr("Group streak: \(togetherDuration(st.current, card.unit))"), streak: st.current, paused: groupPaused))
                        .font(.title2.weight(.bold)).foregroundStyle(Theme.text)
                        .accessibilityLabel(Text(verbatim: tr("Group streak, \(togetherDuration(st.current, card.unit))")))
                        .accessibilityIdentifier("group-streak")
                    Text(tr("Best together: \(st.best)")).font(.subheadline).foregroundStyle(Theme.textSecondary)
                    if let t = card.tally {
                        Text(tr("\(t.done) of \(t.of) done, needs \(t.needed)")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                            .accessibilityIdentifier("group-tally")
                    }
                    if let myRow, myRow.state == .joining, let mine {
                        Text(verbatim: countsFromText(mine, s.goal)).font(.subheadline).foregroundStyle(Theme.textSecondary)
                    }
                    if let line = model.quietLine(s) {
                        Text(verbatim: line).font(.subheadline).foregroundStyle(Theme.warn).accessibilityIdentifier("quiet-line")
                    }
                    Text(tr("Goal: \(s.goal.schedule.summary)")).font(.subheadline).foregroundStyle(Theme.textSecondary)
                    if let p = st.currentPeriod?.period, p.start != p.end {
                        Text(verbatim: dates(p)).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    if let note = model.publicStateNote(s) {
                        Text(verbatim: note).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    }
                    if s.pub?.isOwner == true || s.pub?.joinState == .requested { NotifyOffLine() }
                    if s.legacyFresh == true {
                        Text(SharingTexts.legacyFresh).font(.subheadline).foregroundStyle(Theme.textSecondary)
                    }
                    // Waiting for the owner's Yes: only that line (nothing else is true yet).
                    if s.pub?.joinState != .requested, let note = stateNote(st.state) {
                        Text(verbatim: note).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                    }
                }
                block(tr("People")) {
                    ForEach(card.lines) { line in
                        HStack {
                        HStack {
                            MemberNameMark(name: line.isMe ? model.selfLabel : line.name, line: line)
                            Spacer()
                            if line.showsCount {
                                Text(verbatim: lineText(line.kind, unit: line.unit)).monospacedDigit()
                                    .foregroundStyle(line.met ? Theme.good : Theme.textSecondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        // Nudge: a friend who has not checked in yet; once a day (docs/GROUPS_VS_PERSONAL_DESIGN.md 13).
                        if !line.isMe, let m = s.members.first(where: { $0.memberID == line.id }) {
                            if model.canNudge(s, member: m) {
                                Button(tr("Nudge")) { model.nudge(s, member: m) }
                                    .font(.caption.weight(.semibold)).buttonStyle(.bordered).tint(Theme.accent)
                                    .accessibilityLabel(Text(tr("Nudge \(line.name)")))
                                    .accessibilityIdentifier("nudge-button")
                            } else if model.nudgedToday(s, user: m.userID) {
                                Text(tr("Nudged")).font(.caption).foregroundStyle(Theme.textSecondary)
                                    .accessibilityIdentifier("nudged-label")
                            }
                        }
                        // P9: today's photo of this person, blurred until tapped (mine is not blurred).
                        let user = line.isMe ? s.pub?.myUserID : s.members.first(where: { $0.memberID == line.id })?.userID
                        if let photo = model.todayPhoto(s, user: user) {
                            PhotoThumb(streakID: s.id, photo: photo, size: 36, blurred: !line.isMe)
                        }
                        }
                        .contextMenu {
                            if (s.pub?.isOwner == true && s.pub?.joinState == .joined), !line.isMe,
                               let m = s.members.first(where: { $0.memberID == line.id }), m.userID != nil, m.leftDay == nil {
                                Button(SharingTexts.removeButton, role: .destructive) { removing = m }
                            }
                        }
                    }
                    if let total = card.total {
                        Text(tr("\(total.done) / \(total.target) check-ins")).font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                let recent = Array(model.visiblePhotos(s).filter(\.showsImage).sorted { $0.day > $1.day }.prefix(12))
                if !recent.isEmpty {
                    block(tr("Photos")) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                            ForEach(recent, id: \.name) { p in
                                PhotoThumb(streakID: s.id, photo: p, size: 64, blurred: p.userID != s.pub?.myUserID)
                            }
                        }
                    }
                }
                let runs: [SharedPeriodRun] = s.pub?.joinState == .requested ? [] : Array(model.sharedRules.effectiveLedger(s).suffix(5).reversed())
                if !runs.isEmpty {
                    block(tr("Past periods")) {
                        ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                            HStack {
                                Text(verbatim: outcomeWord(r.outcome))
                                Spacer()
                                Text(verbatim: "×\(r.count)").monospacedDigit().foregroundStyle(Theme.textSecondary)
                            }
                            .font(.subheadline)
                        }
                    }
                }
                // The owner (or the creator before it is shared) invites with Apple's sharing sheet.
                // It is never greyed out for iCloud: a tap always does something (the sheet, or why not).
                // Owner: join requests, each one Yes/No (D1).
                if let pub = s.pub, pub.isOwner, pub.joinState == .joined, !pub.requests.isEmpty {
                    block(tr("Wants to join")) {
                        ForEach(pub.requests, id: \.userID) { r in
                            Button { answering = r } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: r.name.isEmpty ? tr("Friend") : r.name).foregroundStyle(Theme.text)
                                        // The name is self-chosen: show when they asked, and a warning for someone removed before.
                                        if let at = r.askedAt {
                                            Text(tr("Asked \(DateText.shortDay(at))")).font(.caption).foregroundStyle(Theme.textSecondary)
                                        }
                                        if r.wasRemoved == true {
                                            Text(tr("Was removed before")).font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
                                        }
                                    }
                                    Spacer()
                                    Text(tr("Answer")).foregroundStyle(Theme.accent)
                                }
                            }
                            .accessibilityIdentifier("join-request")
                        }
                    }
                }
                if let pub = s.pub, pub.isOwner, pub.joinState == .joined {
                    block(tr("Requests")) {
                        AsyncButton(tr("Check for requests")) { model.pollRestart(); await model.checkForRequests() }
                            .buttonStyle(.campfireSecondary)
                            .accessibilityIdentifier("check-requests")
                        if let c = pub.requestCheck { Text(verbatim: requestCheckSummary(c)).font(.caption).foregroundStyle(c.error == nil ? Theme.textSecondary : Theme.warn) }
                    }
                }
                if let pub = s.pub, !pub.isOwner, pub.joinState == .requested {
                    block(tr("Your request")) {
                        AsyncButton(tr("Check for an answer")) { model.pollRestart(); await model.checkForRequests() }
                            .buttonStyle(.campfireSecondary)
                        if let c = pub.requestCheck { Text(verbatim: requestCheckSummary(c)).font(.caption).foregroundStyle(c.error == nil ? Theme.textSecondary : Theme.warn) }
                    }
                }
                if let pub = s.pub, pub.isOwner, pub.requestsFlooded {
                    block(tr("Wants to join")) {
                        Text(tr("Many unknown requests. Reset the invite link.")).font(.subheadline).foregroundStyle(Theme.warn)
                    }
                }
                let canInvite = s.pub.map { $0.isOwner && $0.joinState == .joined }
                    ?? s.members.contains { $0.memberID == AppData.meID && $0.isCreator }
                if s.endedDay == nil && canInvite {
                    Button(tr("Invite people")) { invite() }
                        .buttonStyle(.campfireSecondary)
                        .disabled(inviting || model.sharingBusy)
                        .accessibilityIdentifier("shared-invite")
                }
            }
            .padding(Theme.Space.l)
        }
        // Room below the last button, so it scrolls fully clear of the floating tab bar.
        .contentMargins(.bottom, 72, for: .scrollContent)
        .navigationTitle(s.goal.name)
        .navigationDestination(item: $editingMine) { HabitEditor(habit: $0).environmentObject(model) }
        .toolbar {
            // Delete when alone, Leave (and End for the owner) with others, Remove from this phone once it ended. Behind "···"
            // so nobody taps them by accident; every one still asks Yes/No.
            let actions = model.sharedActions(s)
            if !actions.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    MoreMenu(identifier: "group-more") {
                        ForEach(actions, id: \.self) { action in
                            switch action {
                            case .delete: Button(tr("Delete shared streak"), systemImage: "trash", role: .destructive) { confirmDelete = true }
                            case .leave: Button(tr("Leave shared streak"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmLeave = true }
                            case .end: Button(tr("End for everyone"), systemImage: "flag.checkered", role: .destructive) { confirmEnd = true }
                            case .removeFromPhone: Button(SharingTexts.forgetButton, systemImage: "iphone.slash", role: .destructive) { confirmForget = true }
                            }
                        }
                    }
                }
            }
            if model.canRenameSharedStreak(s) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { renameDraft = s.goal.name; renameEmoji = s.goal.emoji; renameNotice = nil; renaming = true } label: { Image(systemName: "pencil") }
                        .frame(width: 44, height: 44)
                        .accessibilityLabel(Text(tr("Edit name")))
                        .accessibilityIdentifier("rename-shared")
                }
            }
        }
        .sheet(isPresented: $renaming) {
            NavigationStack {
                Form {
                    Section {
                        TextField(tr("Shared streak name"), text: $renameDraft)
                            .onChange(of: renameDraft) { _, new in
                                if new.count > AppModel.sharedNameMax { renameDraft = String(new.prefix(AppModel.sharedNameMax)) }
                                renameNotice = nil
                            }
                            .accessibilityIdentifier("rename-field")
                        EmojiPickerRow(emoji: $renameEmoji)
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let renameNotice { Text(verbatim: renameNotice).foregroundStyle(Theme.warn) }
                            Text(tr("Everyone in this shared streak sees the new name. Your own habit keeps its name."))
                            Text(tr("Your own name, emoji and sleep times are under Edit my habit."))
                        }
                    }
                    .campfireRow()
                }
                .campfireScreen()
                .navigationTitle(tr("Edit name"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { renaming = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(tr("Save")) {
                            switch model.renameSharedStreak(streakID, to: renameDraft, emoji: renameEmoji) {
                            case .ok: renaming = false
                            case .empty: renameNotice = tr("Type a name.")
                            case .filtered: renameNotice = tr("This name can't be used.")
                            case .notOwner: renameNotice = tr("Only the owner can do this.")
                            }
                        }
                        .accessibilityIdentifier("rename-save")
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .sheet(isPresented: $changingHabit) { ChangeMyHabitSheet(streakID: streakID).environmentObject(model) }
        .alert(tr("Take back this check-in?"), isPresented: $confirmUndo) {
            Button(tr("Take back"), role: .destructive) {
                if let h = undoHabit { model.toggleToday(habit: h) }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("This also deletes today's photo and note.")) }
        .sheet(isPresented: $askName) { NameSheet { invite() }.environmentObject(model) }
        .sheet(item: $inviteLink, onDismiss: { model.presentPendingNotifyPrompt() }) { item in InviteLinkSheet(name: s.goal.name, link: item.link, streakID: s.pub?.isOwner == true ? s.id : nil).environmentObject(model) }
        .alert(answering.map { SharingTexts.joinQuestion($0.name.isEmpty ? tr("Friend") : $0.name, s.goal.name) } ?? "",
               isPresented: Binding(get: { answering != nil }, set: { if !$0 { answering = nil } })) {
            Button(SharingTexts.yes) {
                if let r = answering { Task { await model.answerJoinRequest(streakID, user: r.userID, yes: true) } }
                answering = nil
            }
            Button(SharingTexts.no, role: .destructive) {
                if let r = answering { Task { await model.answerJoinRequest(streakID, user: r.userID, yes: false) } }
                answering = nil
            }
            Button(tr("Not now"), role: .cancel) { answering = nil }
        }
        .alert(SharingTexts.inviteFailedTitle, isPresented: Binding(get: { inviteProblem != nil }, set: { if !$0 { inviteProblem = nil } })) {
            if let details = inviteProblem?.details {
                Button(SharingTexts.copyDetails) { UIPasteboard.general.string = details; inviteProblem = nil }
            }
            Button(tr("OK"), role: .cancel) { inviteProblem = nil }
        } message: {
            // The friendly line first, then the real cause (step and CloudKit code) so a report can name it.
            Text(verbatim: [inviteProblem?.message, inviteProblem?.cause].compactMap { $0 }.joined(separator: "\n\n"))
        }
        .alert(SharingTexts.deleteQuestion(s.goal.name), isPresented: $confirmDelete) {
            Button(SharingTexts.yes, role: .destructive) { Task { if await model.leaveSharedStreak(streakID) { dismiss() } } }
            Button(SharingTexts.no, role: .cancel) {}
        } message: {
            Text(tr("Your own habit and streak stay."))
        }
        .alert(SharingTexts.leaveQuestion(s.goal.name), isPresented: $confirmLeave) {
            Button(SharingTexts.yes, role: .destructive) { Task { if await model.leaveSharedStreak(streakID) { dismiss() } } }
            Button(SharingTexts.no, role: .cancel) {}
        } message: {
            Text(s.pub?.isOwner == true
                 ? tr("Your own habit and streak stay. The others keep going, and one of them becomes the owner.")
                 : tr("Your own habit and streak stay. The others keep going without you."))
        }
        .alert(SharingTexts.endQuestion(s.goal.name), isPresented: $confirmEnd) {
            Button(SharingTexts.yes, role: .destructive) { Task { await model.endSharedStreak(streakID) } }
            Button(SharingTexts.no, role: .cancel) {}
        } message: {
            Text(tr("The group streak stops for everyone, and nobody can check in to it. Everyone keeps their own habit and streak."))
        }
        .alert(SharingTexts.forgetQuestion(s.goal.name), isPresented: $confirmForget) {
            Button(SharingTexts.yes, role: .destructive) { Task { await model.forgetSharedStreak(streakID); dismiss() } }
            Button(SharingTexts.no, role: .cancel) {}
        } message: {
            Text(tr("Only this phone forgets it. Your own habit and streak stay."))
        }
        .alert(removing.map { SharingTexts.removeTitle($0.name) } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(SharingTexts.yes, role: .destructive) {
                if let user = removing?.userID { Task { await model.removeFromSharedStreak(streakID, user: user) } }
                removing = nil
            }
            Button(SharingTexts.no, role: .cancel) { removing = nil }
        }
    }

    /// The invite link sheet, or an alert saying why it cannot open (no iCloud, or the share failed).
    private func invite() {
        // Other people see my name, so a valid one comes first (docs/NOTIFY_JOIN_PLAN.md 4).
        guard model.nameReady else { askName = true; return }
        inviting = true
        Task {
            defer { inviting = false }
            switch await model.startInvite(sharedStreak: streakID) {
            case .problem(let p): inviteProblem = p
            case .link(let link): inviteLink = InviteLinkItem(link: link)
            }
        }
    }

    private func block(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        CampfireCard {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(verbatim: title).font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary).textCase(.uppercase)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
        }
    }

    private func dates(_ p: SharedStreakPeriod) -> String {
        let f = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)
        return "\(p.start.start(in: model.timeZone).formatted(f)) – \(p.end.start(in: model.timeZone).formatted(f))"
    }

    /// "Starts Fri, Dec 4": a joiner counts from the day they join; only a future start day or the next due day waits.
    private func startsText(_ m: SharedStreakMember, _ goal: SharedStreakGoal) -> String {
        let startText = DateText.shortDay(firstGroupDay(m, goal))
        return tr("Starts \(startText)")
    }

    private func firstGroupDay(_ m: SharedStreakMember, _ goal: SharedStreakGoal) -> LocalDay {
        goal.rule(at: model.todayKey) == .majority ? SharedStreakPeriods.activeFromNextPeriod(m, goal: goal) : SharedStreakPeriods.activeFrom(m, goal: goal)
    }

    /// D10: "Counts for the group from tomorrow / next week. Today counts for your own streak."
    private func countsFromText(_ m: SharedStreakMember, _ goal: SharedStreakGoal) -> String {
        let first = firstGroupDay(m, goal)
        if first == model.todayKey.adding(1) { return tr("Counts for the group from tomorrow. Until then your check-ins count for your own streak.") }
        if case .timesPerPeriod = goal.schedule, first <= model.todayKey.adding(7) {
            return tr("Counts for the group from next week. Until then your check-ins count for your own streak.")
        }
        return tr("Counts for the group from \(DateText.shortDay(first)). Until then your check-ins count for your own streak.")
    }

    private func stateNote(_ state: SharedStreakState) -> String? {
        switch state {
        case .waiting: tr("Waiting for others to join")
        case .paused: tr("Paused this time")
        case .broken(let lost): tr("Lost a run of \(lost). New period, new start.")
        case .unsupported: tr("Update the app to see this shared streak.")
        case .ended: tr("This shared streak has ended.")
        case .active: nil
        }
    }

    private func lineText(_ k: TodayViewModel.SharedLine.Kind, unit: TodayViewModel.Unit = .day) -> String { sharedLineText(k, unit: unit) }

    private func outcomeWord(_ o: SharedPeriodOutcome) -> String {
        switch o {
        case .succeeded: tr("Done together")
        case .broken: tr("Missed")
        case .paused: tr("Paused")
        case .waiting: tr("Waiting")
        }
    }
}

/// "2/3 → 3/3 ✓  🔥 Week 9 Together", shown after my check-in completes a shared goal. VoiceOver hears a sentence (and
/// an announcement); with VoiceOver on it stays until tapped.
struct SharedCompletionBanner: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private func spoken(_ c: SharedCompletion) -> String {
        let moment = togetherMoment(c.count, c.unit)
        let after = String(c.myAfter), target = String(c.target)
        let base = tr("You did \(after) of \(target). \(c.name): \(moment).")
        return c.newBest ? base + " " + tr("New best together!") : base
    }

    var body: some View {
        Group {
            if let c = model.sharedCompletion {
                Button { withAnimation(reduceMotion ? nil : .easeOut) { model.sharedCompletion = nil } } label: {
                    VStack(spacing: 2) {
                        let (b, a, t, moment) = (String(c.myBefore), String(c.myAfter), String(c.target), togetherMoment(c.count, c.unit))
                        Text(tr("\(b)/\(t) → \(a)/\(t) ✓   🔥 \(moment)"))
                            .font(c.newBest ? .headline : .subheadline.weight(.semibold))
                        if c.newBest { Text(tr("New best together!")).font(.subheadline.weight(.heavy)) }
                    }
                    // Inverted warm brown / cream so it stands out over any card: 9.3:1 light, 9.7:1 dark.
                    .foregroundStyle(Theme.card)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(Theme.text).shadow(color: .black.opacity(0.25), radius: 8, y: 3))
                    .overlay(Capsule().stroke(Theme.warn, lineWidth: c.newBest ? 2 : 0))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Theme.Space.l)
                .padding(.bottom, Theme.Space.s)      // above the tab bar: covers no greeting or title
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .sensoryFeedback(c.newBest ? .impact(weight: .heavy) : .success, trigger: c.id)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: spoken(c)))
                .accessibilityHint(Text(tr("Double-tap to close.")))
                .accessibilityAddTraits(.isStaticText)
                .onAppear { AccessibilityNotification.Announcement(spoken(c)).post() }
                .task(id: c.count) {
                    guard !voiceOver else { return }                 // VoiceOver users close it themselves
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    withAnimation(reduceMotion ? nil : .easeOut) { model.sharedCompletion = nil }
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: model.sharedCompletion)
    }
}
