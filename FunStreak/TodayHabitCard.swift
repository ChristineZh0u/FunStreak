import SwiftUI

/// One habit on the Today screen: streak, today's state, and the action to keep the streak alive.
/// A completed card stays on screen (it never disappears). Tapping the name area opens details and edit.
struct TodayHabitCard: View {
    @EnvironmentObject private var model: AppModel
    let card: TodayViewModel.HabitCard
    let reduceMotion: Bool
    @State private var bounce = 0

    private var done: Bool {
        card.completion == .complete || card.completion == .sleepPending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                NavigationLink(value: card.id) {
                    HStack(spacing: 12) {
                        Text(verbatim: card.emoji).font(.largeTitle)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: card.name).font(.headline)
                            streakLine
                        }
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if card.dueToday || card.periodProgress != nil { actionButton }
            }
            statusLine
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(background))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(card.atRisk ? Color.orange.opacity(0.7) : .clear, lineWidth: 1.5))
        .sensoryFeedback(.success, trigger: bounce)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: a11yLabel))
    }

    @ViewBuilder private var streakLine: some View {
        HStack(spacing: 6) {
            FlameImage(state: card.flame, size: 18)
            if card.streak > 0 {
                Text(verbatim: streakPhrase(card.streak, card.unit)).font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(tr("No streak yet")).font(.subheadline).foregroundStyle(.secondary)
            }
            if let tag = card.exceptionTag { tagView(tag) }
        }
    }

    @ViewBuilder private func tagView(_ tag: TodayViewModel.ExceptionTag) -> some View {
        Text(tag == .excused ? tr("excused") : tr("pending"))
            .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(.gray.opacity(0.2)))
    }

    @ViewBuilder private var statusLine: some View {
        if let p = card.periodProgress, p.done < p.target {
            Text(verbatim: periodProgressText(p)).font(.caption).foregroundStyle(.secondary)
        } else if card.atRisk {
            Label(tr("STREAK AT RISK"), systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
        } else {
            Text(verbatim: statusText).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch card.completion {
        case .complete: return tr("You’re good for today.")
        case .sleepPending: return tr("Sleeping. Your streak is settled in the morning.")
        case .sleepFailed: return tr("📱 Phone used after bedtime")
        case .incomplete:
            if card.exceptionTag == .excused { return tr("Excused today. Your streak is safe.") }
            if !card.dueToday { return tr("Not due today.") }
            return card.isSleep ? tr("Go to bed on time to keep it alive.") : tr("Complete today to keep it alive.")
        }
    }

    private func periodProgressText(_ p: (done: Int, target: Int)) -> String {
        switch card.unit {
        case .week: return tr("\(p.done) of \(p.target) this week")
        case .month: return tr("\(p.done) of \(p.target) this month")
        case .year: return tr("\(p.done) of \(p.target) this year")
        case .day: return tr("\(p.done) of \(p.target)")
        }
    }

    @ViewBuilder private var actionButton: some View {
        if card.isSleep {
            // Sleep habits keep their existing going-to-bed semantics: the button toggles tonight's "going to bed".
            if done {
                Button(tr("Goodnight!")) { check() }.buttonStyle(.bordered).disabled(card.completion == .sleepFailed)
            } else {
                Button(tr("Going to bed")) { check() }.buttonStyle(.borderedProminent).disabled(card.completion == .sleepFailed)
            }
        } else if card.completion == .complete {
            // Match the green "done" state; green is a system color so it stays readable in light and dark.
            Button(tr("Completed"), systemImage: "checkmark") { check() }   // tap again to undo, as today
                .buttonStyle(.bordered)
                .tint(.green)
        } else {
            Button(tr("Complete")) { check() }.buttonStyle(.borderedProminent)
        }
    }

    private var background: Color {
        if card.atRisk { return Color.orange.opacity(0.10) }
        if done { return Color.green.opacity(0.10) }
        return Color(.secondarySystemBackground)
    }

    private func check() {
        if reduceMotion { model.toggleToday(habit: card.id) }
        else { withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) { model.toggleToday(habit: card.id); bounce += 1 } }
    }

    private var a11yLabel: String {
        let state = done ? tr("completed today") : tr("not completed today")
        let streak = card.streak > 0 ? "\(streakPhrase(card.streak, card.unit)), " : ""
        let action = (card.dueToday && !done) ? ", \(tr("button: complete"))" : ""
        return "\(card.name), \(streak)\(state)\(action)"
    }
}

