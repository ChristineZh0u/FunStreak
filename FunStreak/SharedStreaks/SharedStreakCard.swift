import SwiftUI

/// "N days/weeks together" for the shared streak's own number (never a personal streak).
func togetherPhrase(_ value: Int, _ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("\(value) days together")
    case .week: return tr("\(value) weeks together")
    case .month: return tr("\(value) months together")
    case .year: return tr("\(value) years together")
    }
}

/// "12 days" / "3 weeks": the length of a shared streak without a noun after it.
func togetherDuration(_ value: Int, _ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("\(value) days")
    case .week: return tr("\(value) weeks")
    case .month: return tr("\(value) months")
    case .year: return tr("\(value) years")
    }
}

/// "shared with 1 person" / "shared with 2 people" (the others, not counting me).
func sharedWithPhrase(_ others: Int) -> String {
    others == 1 ? tr("shared with 1 person") : tr("shared with \(max(0, others)) people")
}

/// One shared streak on Today: something we are building together. No ranking, no medals.
struct SharedStreakCardView: View {
    @EnvironmentObject private var model: AppModel
    let card: TodayViewModel.SharedCard
    /// My linked habit was deleted: say so (relink or leave on the detail screen).
    var myHabitMissing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HabitTile(emoji: card.emoji, name: card.name, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: card.name).font(.headline).foregroundStyle(Theme.text)
                    HStack(spacing: 4) {
                        FlameImage(state: card.metTogether ? .done : .normal, size: 18)
                        Text(verbatim: togetherPhrase(card.current, card.unit)).font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.text)
                    }
                }
                Spacer(minLength: 4)
                if let total = card.total {
                    Text(tr("\(total.done) / \(total.target) check-ins")).font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            if myHabitMissing {
                Text(tr("Your habit for this was deleted. Link another one or leave.")).font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.warn)
            }
            if let note = stateNote {
                Text(verbatim: note).font(.caption.weight(.semibold)).foregroundStyle(Theme.text)
            }
            if let t = card.tally {
                Text(tr("\(t.done) of \(t.of) done, needs \(t.needed)")).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            ForEach(card.lines) { line in
                HStack {
                    MemberNameMark(name: line.isMe ? model.selfLabel : line.name, line: line).font(.subheadline)
                    Spacer()
                    if line.showsCount {
                        Text(verbatim: sharedLineText(line.kind, unit: line.unit)).font(.subheadline.monospacedDigit())
                            .foregroundStyle(line.met ? Theme.good : Theme.textSecondary)
                        if line.met { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Theme.good) }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(card.metTogether ? Theme.done : Theme.row))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11y))
    }

    private var stateNote: String? {
        switch card.state {
        case .waiting: tr("Waiting for others to join")
        case .paused: tr("Paused this time")
        case .broken(let lost): tr("Lost a run of \(lost). New period, new start.")
        case .unsupported: tr("Update the app to see this shared streak.")
        case .ended: tr("This shared streak has ended.")
        case .active: nil
        }
    }

    private var a11y: String {
        let people = card.lines.map { sharedLineA11y($0, name: $0.isMe ? model.selfLabel : $0.name) }.joined(separator: ", ")
        return "\(card.name), \(togetherPhrase(card.current, card.unit)). \(stateNote.map { $0 + ". " } ?? "")\(people)"
    }
}

/// "2/3", "Starts soon", "Excused", "Away" on the right of a person's row (the count only when the target is above 1).
func sharedLineText(_ k: TodayViewModel.SharedLine.Kind, unit: TodayViewModel.Unit = .day) -> String {
    switch k {
    case .progress(let done, let target): "\(done)/\(target)"
    case .joining: unit == .day ? tr("Counts from tomorrow") : tr("Counts from next week")
    case .excused: tr("Excused")
    case .away: tr("Away")
    }
}

/// The small note after a name when the check-in is there but counts later or elsewhere.
func memberPendingText(_ pending: String?) -> String? {
    switch pending {
    case "sleep": tr("counts after waking")
    case "ahead": tr("checked in for tomorrow (their time)")
    case "joining": tr("checked in")
    default: nil
    }
}

/// "Mia, checked in, 12 day streak" (plus "2/3" for a count goal, or "Starts soon" and the like).
func sharedLineA11y(_ line: TodayViewModel.SharedLine, name: String) -> String {
    if case .progress(let done, let target) = line.kind {
        var base = line.mark.accessibility(name: name, streak: line.streak, unit: line.unit)
        if line.pending == "sleep" { base += ", " + tr("counts after waking") }
        if line.pending == "ahead" { base = "\(name), " + tr("checked in for tomorrow (their time)") }
        return target > 1 ? "\(base), \(done)/\(target)" : base
    }
    if line.pending == "joining" { return "\(name), \(tr("checked in")), \(sharedLineText(line.kind, unit: line.unit))" }
    return "\(name), \(sharedLineText(line.kind, unit: line.unit))"
}

/// A person's name with the small mark right after it (Snapchat style): "Mia 🔥 12", "Kai ⌛", or the name alone.
struct MemberNameMark: View {
    @EnvironmentObject private var model: AppModel
    let name: String
    let line: TodayViewModel.SharedLine
    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 28

    var body: some View {
        HStack(spacing: 4) {
            // The picture before the name; the marks stay after it.
            PersonAvatar(avatar: line.isMe ? model.myAvatar : line.avatar, name: name, seed: line.id.uuidString, size: avatarSize)
                .padding(.trailing, 4)
            Text(verbatim: name).foregroundStyle(Theme.text)
            let mark = line.mark.text(streak: line.streak, unit: line.unit)
            if !mark.isEmpty {
                Text(verbatim: mark).font(.footnote.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("member-mark")
            }
            // Checked in, but the number moves later: say when, instead of leaving an old number next to a new flame.
            if let note = memberPendingText(line.pending) {
                Text(verbatim: note).font(.caption2).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    .accessibilityIdentifier("member-pending")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: sharedLineA11y(line, name: name)))
    }
}

/// Every shared streak ("See all" from Today).
struct SharedStreaksListView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(TodayViewModel(model).allSharedCards) { card in
                    NavigationLink(value: TodayRoute.shared(card.id)) { SharedStreakCardView(card: card) }.buttonStyle(.plain)
                }
            }
            .padding()
        }
        .background(Theme.page.ignoresSafeArea())
        .navigationTitle(tr("Shared Streaks"))
        .onAppear { model.watchStart() }
        .onDisappear { model.watchStop() }
    }
}
