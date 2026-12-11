import SwiftUI

/// The habit's picture on Today: the emoji on a warm tile.
/// Hook for pixel art: an asset named `habit-<name>` (lower-cased, spaces as dashes, e.g. `habit-read`) replaces the
/// emoji when it exists.
struct HabitTile: View {
    let emoji: String
    let name: String
    var size: CGFloat = 44

    static func assetName(_ name: String) -> String {
        "habit-" + name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
    }

    var body: some View {
        Group {
            if let art = UIImage(named: Self.assetName(name)) {
                Image(uiImage: art).resizable().interpolation(.none).scaledToFit().padding(4)
            } else {
                Text(verbatim: emoji).font(.system(size: size * 0.68))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One habit row in the cream Today sheet: tile, name, streak and best, and the way to check in.
/// A completed row stays on screen. Tapping the name area opens details and edit.
struct TodayHabitCard: View {
    @EnvironmentObject private var model: AppModel
    let card: TodayViewModel.HabitCard
    let reduceMotion: Bool
    @State private var bounce = 0
    @State private var confirmUndo = false
    @State private var tapGate = TapGate()
    @State private var inviteStart = false

    private var done: Bool { card.completion == .complete || card.completion == .sleepPending }
    private var isLimit: Bool { [.limitUnder, .limitOver, .limitPaused, .limitNotStarted].contains(card.completion) }
    /// The square's state: for a period habit, today's tick; otherwise done today.
    private var ticked: Bool { card.periodProgress != nil ? card.doneToday : card.completion == .complete }

    var body: some View {
        HStack(spacing: 12) {
            rowLink {
                HStack(spacing: 12) {
                    HabitTile(emoji: card.emoji, name: card.name)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: card.name).font(.headline).foregroundStyle(.primary)
                        streakLine
                        if let shared = card.shared { sharedLine(shared) }
                        if card.streak > 0 || card.best > 0 {
                            Text(verbatim: bestPhrase(card.best, card.unit)).font(.subheadline).foregroundStyle(Color("WarmSecondary"))
                        }
                        tags
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The row opens the habit; the check-in square is its own button (review 1.1: it was unreachable by VoiceOver).
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: a11yLabel))
            if let p = card.periodProgress { periodDots(p) }
            if (card.dueToday || card.periodProgress != nil) && !isLimit { actionButton }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(done ? Color("DoneRow") : Color("CreamRow")))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(card.atRisk ? Color("FlameOrange").opacity(0.8) : .clear, lineWidth: 1.5))
        .contextMenu {
            if model.canInviteFriends(habit: card.id) {
                Button { inviteStart = true } label: { Label(tr("Invite friends"), systemImage: "person.badge.plus") }
            }
        }
        .inviteFriendsFlow(habit: card.id, start: $inviteStart)
        .sensoryFeedback(.success, trigger: bounce) { _, _ in ticked }
        .alert(tr("Take back this check-in?"), isPresented: $confirmUndo) {
            Button(tr("Take back"), role: .destructive) { toggle() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("This also deletes today's photo and note.")) }
    }

    /// The row opens the habit, or the shared streak when this card speaks for one.
    @ViewBuilder private func rowLink<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if let s = card.shared { NavigationLink(value: TodayRoute.shared(s.streakID)) { content() } }
        else { NavigationLink(value: card.id) { content() } }
    }

    /// "Together: 12 days · 2 of 3 done today", with a small people badge. Part of this card, not a second card.
    @ViewBuilder private func sharedLine(_ s: TodayViewModel.SharedBadge) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "person.2.fill").font(.caption).foregroundStyle(Color("WarmSecondary")).accessibilityHidden(true)
                Text(verbatim: "\(s.people)").font(.caption.weight(.semibold)).foregroundStyle(Color("WarmBrown"))
                    .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Color("WarmBrown").opacity(0.12)))
                    .accessibilityHidden(true)
                Text(verbatim: tr("Together: \(togetherDuration(s.together, s.unit))")).font(.subheadline).foregroundStyle(Color("WarmSecondary"))
            }
            if s.counted > 0 {
                Text(verbatim: tr("\(s.met) of \(s.counted) done today")).font(.subheadline).foregroundStyle(Color("WarmSecondary"))
            }
        }
        .accessibilityIdentifier("shared-badge")
    }

    @ViewBuilder private var streakLine: some View {
        HStack(spacing: 4) {
            FlameImage(state: card.flame, size: 18)
            Text(verbatim: card.streak > 0 ? streakPhrase(card.streak, card.unit) : tr("No streak yet"))
                .font(.subheadline).foregroundStyle(Color("WarmBrown"))
                .lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    /// At risk, excused / pending, and the sleep states, as small tags under the best line.
    @ViewBuilder private var tags: some View {
        if card.atRisk {
            Text(tr("⚠️ Streak at risk")).font(.caption.weight(.semibold)).foregroundStyle(Color("WarmBrown"))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Capsule().fill(Color("FlameOrange").opacity(0.22)))
        }
        if let tag = card.exceptionTag {
            Text(tag == .excused ? tr("excused") : tr("pending"))
                .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                .background(Capsule().fill(.gray.opacity(0.2)))
        }
        if let sleepText {
            Text(verbatim: sleepText).font(.caption).foregroundStyle(Color("WarmSecondary"))
        }
    }

    private var sleepText: String? {
        switch card.completion {
        case .sleepPending: tr("Sleeping. Your streak is settled in the morning.")
        case .sleepFailed: tr("📱 Phone used after bedtime")
        case .limitUnder: tr("📱 Under your limit so far. The day counts at 4 AM.")
        case .limitOver: tr("📱 Over your limit today")
        case .limitPaused: tr("⏸ Paused: needs Screen Time access")
        case .limitNotStarted: tr("📱 Tracking starts tomorrow")
        default: card.exceptionTag == .excused ? tr("Excused today. Your streak is safe.") : nil
        }
    }

    private func periodDots(_ p: (done: Int, target: Int)) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(verbatim: periodProgressText(p)).font(.caption).foregroundStyle(Color("WarmSecondary"))
            HStack(spacing: 4) {
                ForEach(0..<min(p.target, 7), id: \.self) { i in
                    Circle()
                        .fill(i < p.done ? Color("WarmGreen") : .clear)
                        .overlay(Circle().stroke(Color("WarmGreen"), lineWidth: 1.5))
                        .frame(width: 12, height: 12)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func periodProgressText(_ p: (done: Int, target: Int)) -> String {
        switch card.unit {
        case .week: return tr("\(p.done) / \(p.target) this week")
        case .month: return tr("\(p.done) / \(p.target) this month")
        case .year: return tr("\(p.done) / \(p.target) this year")
        case .day: return tr("\(p.done) of \(p.target)")
        }
    }

    @ViewBuilder private var actionButton: some View {
        if card.isSleep {
            // Sleep habits keep their going-to-bed semantics: the button toggles tonight's "going to bed".
            if done {
                Button(tr("Goodnight!")) { check() }.buttonStyle(.bordered).tint(Color("WarmGreen"))
                    .disabled(card.completion == .sleepFailed)
            } else {
                Button(tr("Going to bed")) { check() }.buttonStyle(.borderedProminent).tint(Color("WarmGreenText"))
                    .disabled(card.completion == .sleepFailed)
            }
        } else {
            // A big rounded square: tap to check in, tap again to undo (as before).
            Button { check() } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.Radius.chip)
                        .fill(ticked ? Color("WarmGreen") : .clear)
                    RoundedRectangle(cornerRadius: Theme.Radius.chip)
                        .stroke(ticked ? Color("WarmGreen") : Color("WarmSecondary"), lineWidth: 2)
                    if ticked { Image(systemName: "checkmark").font(.title3.weight(.bold)).foregroundStyle(.white).transition(reduceMotion ? .identity : .scale.combined(with: .opacity)) }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6), value: ticked)
            }
            .buttonStyle(PressEffectStyle())
            .accessibilityLabel(ticked ? tr("Completed") : tr("Complete"))
            .accessibilityValue(Text(verbatim: card.name))
        }
    }

    private func check() {
        // A second tap right after the first must not undo it.
        guard tapGate.accept() else { return }
        // Taking back a check-in that has a photo or a note would delete them too: ask first (review 1.9).
        if ticked && model.hasPostToday(card.id) { confirmUndo = true; return }
        toggle()
    }

    private func toggle() {
        if reduceMotion { model.toggleToday(habit: card.id) }
        else { withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) { model.toggleToday(habit: card.id); bounce += 1 } }
    }

    private var a11yLabel: String {
        let state = done ? tr("completed today") : tr("not completed today")
        let streak = card.streak > 0 ? "\(streakPhrase(card.streak, card.unit)), " : ""
        let risk = card.atRisk ? ", \(tr("⚠️ Streak at risk"))" : ""
        var shared = ""
        if let s = card.shared {
            shared = sharedWithPhrase(s.people - 1) + ", " + tr("together \(togetherDuration(s.together, s.unit))") + ", "
        }
        return "\(card.name), \(streak)\(shared)\(state)\(risk)"
    }
}
