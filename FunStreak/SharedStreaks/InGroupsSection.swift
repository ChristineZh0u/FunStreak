import SwiftUI

/// The groups one habit counts for: each group's name, "N members, M completed" and its group streak. With two or more groups,
/// one line says that the single check-in counts for each and every group judges its own majority.
struct InGroupsList: View {
    @EnvironmentObject private var model: AppModel
    let habitID: Habit.ID

    var body: some View {
        let groups = model.sharedStreaks(linkedTo: habitID)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(groups) { s in
                let card = TodayViewModel.sharedCard(s, model: model)
                let paused: Bool = { if case .active = card.state { false } else if case .broken = card.state { false } else { true } }()
                HStack(alignment: .center, spacing: 10) {
                    Text(verbatim: s.goal.emoji).font(.title2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: s.goal.name).font(.headline).foregroundStyle(Theme.text)
                        Text(tr("\(String(card.lines.count)) members, \(String(card.tally?.done ?? 0)) completed"))
                            .font(.caption).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Text(verbatim: StreakMark.groupText(togetherDuration(card.current, card.unit), streak: card.current, paused: paused))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("in-group-row")
            }
            if groups.count >= 2 {
                Text(tr("Your one check-in counts for each group. Each group checks on its own whether more than half of its people checked in."))
                    .font(.footnote).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("in-groups-note")
            }
        }
    }
}
