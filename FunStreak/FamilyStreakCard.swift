import SwiftUI

/// One group on Today: its name, the shared flame and how many checked in today. Tapping opens the Groups tab.
/// No ranking and no member list.
struct FamilyStreakCard: View {
    let card: TodayViewModel.FamilyCard
    var open: () -> Void

    private var n: TodayViewModel.FamilyNumbers { card.numbers }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Text(verbatim: "🏡").font(.system(size: 32)).frame(width: 44, height: 44)
                Text(verbatim: card.name).font(.headline).foregroundStyle(.primary).lineLimit(1)
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        FlameImage(state: n.allDone ? .done : .normal, size: 20)
                        Text(tr("\(n.flame) days")).font(.headline).foregroundStyle(Color("WarmBrown"))
                    }
                    Text(n.total == 0 ? tr("Nothing due for the group today.") : tr("\(n.completed) / \(n.total) checked in today"))
                        .font(.subheadline).foregroundStyle(Color("WarmSecondary")).multilineTextAlignment(.trailing)
                }
                Image(systemName: "chevron.right").foregroundStyle(Color("WarmSecondary"))
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(card.name), \(tr("\(n.flame) day family streak")), \(tr("\(n.completed) / \(n.total) checked in today"))"))
        .accessibilityAddTraits(.isButton)
    }
}
