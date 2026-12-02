import SwiftUI

/// The family card on Today: the shared streak, a completed-today count, and a protective message.
/// No ranking and no ordered member list — only small dots (done / not yet), as the brief allows.
struct FamilyStreakCard: View {
    @EnvironmentObject private var model: AppModel
    let card: TodayViewModel.FamilyCard

    private var n: TodayViewModel.FamilyNumbers { card.numbers }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: card.name).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(tr("We’re protecting this together.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: "🔥 \(n.flame)").font(.system(size: 34, weight: .heavy, design: .rounded))
                Text(tr("DAY FAMILY STREAK")).font(.caption.weight(.semibold)).tracking(1).foregroundStyle(.secondary)
            }
            dots
            Text(verbatim: statusText).font(.callout).foregroundStyle(n.allDone ? .secondary : .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11y))
    }

    /// Small dots: one per member counted today, filled when that member is done. No names, no order shown to mean rank.
    @ViewBuilder private var dots: some View {
        HStack(spacing: 6) {
            Text(tr("\(n.completed) / \(n.total) completed today")).font(.subheadline)
            Spacer()
            HStack(spacing: 4) {
                ForEach(0..<max(0, n.total), id: \.self) { i in
                    Circle().fill(i < n.completed ? Color.orange : Color.gray.opacity(0.3)).frame(width: 9, height: 9)
                }
            }
        }
    }

    private var statusText: String {
        if n.total == 0 { return tr("Nothing due for the group today.") }
        if n.allDone { return tr("Everyone is done today.") }
        let left = n.total - n.completed
        return left == 1 ? tr("One more check-in to keep the family streak alive.")
                         : tr("\(left) more check-ins to keep the family streak alive.")
    }

    private var a11y: String {
        "\(card.name), \(tr("\(n.flame) day family streak")), \(tr("\(n.completed) / \(n.total) completed today")). \(statusText)"
    }
}
