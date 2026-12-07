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
            ForEach(card.lines) { line in
                HStack {
                    Text(verbatim: line.isMe ? model.selfLabel : line.name).font(.subheadline).foregroundStyle(Theme.text)
                    Spacer()
                    Text(verbatim: lineText(line.kind)).font(.subheadline.monospacedDigit())
                        .foregroundStyle(line.met ? Theme.good : Theme.textSecondary)
                    if line.met { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Theme.good) }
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

    private func lineText(_ k: TodayViewModel.SharedLine.Kind) -> String {
        switch k {
        case .progress(let done, let target): "\(done)/\(target)"
        case .joining: tr("Starts soon")
        case .excused: tr("Excused")
        case .away: tr("Away")
        }
    }

    private var a11y: String {
        let people = card.lines.map { "\($0.isMe ? model.selfLabel : $0.name) \(lineText($0.kind))" }.joined(separator: ", ")
        return "\(card.name), \(togetherPhrase(card.current, card.unit)). \(stateNote.map { $0 + ". " } ?? "")\(people)"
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
