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

/// One shared streak on Today: something we are building together. No ranking, no medals.
/// Styled with the campfire assets directly (shortcut: switch to Theme once ui-campfire is merged).
struct SharedStreakCardView: View {
    let card: TodayViewModel.SharedCard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HabitTile(emoji: card.emoji, name: card.name, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: card.name).font(.headline).foregroundStyle(.primary)
                    HStack(spacing: 4) {
                        FlameImage(state: card.metTogether ? .done : .normal, size: 18)
                        Text(verbatim: togetherPhrase(card.current, card.unit)).font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color("WarmBrown"))
                    }
                }
                Spacer(minLength: 4)
                if let total = card.total {
                    Text(tr("\(total.done) / \(total.target) check-ins")).font(.caption).foregroundStyle(Color("WarmSecondary"))
                }
            }
            if let note = stateNote {
                Text(verbatim: note).font(.caption.weight(.semibold)).foregroundStyle(Color("WarmBrown"))
            }
            ForEach(card.lines) { line in
                HStack {
                    Text(verbatim: line.isMe ? tr("Me") : line.name).font(.subheadline)
                    Spacer()
                    Text(verbatim: lineText(line.kind)).font(.subheadline.monospacedDigit())
                        .foregroundStyle(line.met ? Color("WarmGreenText") : Color("WarmSecondary"))
                    if line.met { Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(Color("WarmGreenText")) }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(card.metTogether ? Color("DoneRow") : Color("CreamRow")))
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
        case .joining: tr("Joining")
        case .excused: tr("Excused")
        case .away: tr("Away")
        }
    }

    private var a11y: String {
        let people = card.lines.map { "\($0.isMe ? tr("Me") : $0.name) \(lineText($0.kind))" }.joined(separator: ", ")
        return "\(card.name), \(togetherPhrase(card.current, card.unit)). \(stateNote.map { $0 + ". " } ?? "")\(people)"
    }
}

/// Every shared streak ("See all" from Today).
struct SharedStreaksListView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(TodayViewModel(model).sharedCards) { card in
                    NavigationLink(value: TodayRoute.shared(card.id)) { SharedStreakCardView(card: card) }.buttonStyle(.plain)
                }
            }
            .padding()
        }
        .background(Color("PageBackground").ignoresSafeArea())
        .navigationTitle(tr("Shared Streaks"))
    }
}
