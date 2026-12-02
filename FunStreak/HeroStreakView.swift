import SwiftUI

/// "N day/week/month/year streak" for a value and unit, plural-aware, in the app language.
func streakPhrase(_ value: Int, _ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("\(value) day streak")
    case .week: return tr("\(value) week streak")
    case .month: return tr("\(value) month streak")
    case .year: return tr("\(value) year streak")
    }
}

/// The unit word alone ("DAY STREAK" style label under the hero number).
func unitWordUpper(_ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("DAY STREAK")
    case .week: return tr("WEEK STREAK")
    case .month: return tr("MONTH STREAK")
    case .year: return tr("YEAR STREAK")
    }
}

/// The dominant element: a big flame and the current streak number, counting up on completion.
struct HeroStreakView: View {
    let hero: TodayViewModel.Hero
    let reduceMotion: Bool
    /// The number shown; animates toward the real value so a completion rolls 27 -> 28.
    @State private var shown = 0
    @State private var flicker = false

    var body: some View {
        switch hero {
        case .none:
            VStack(spacing: 10) {
                FlameImage(state: .normal, size: 92).opacity(0.4)
                Text(tr("Start your first streak")).font(.title2.bold())
                Text(tr("Keep it going.")).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        case .streak(_, let emoji, let name, let value, let unit, let best, let flame):
            VStack(spacing: 6) {
                FlameImage(state: flame, size: 120)
                    .id(flame)                              // a state change swaps the sprite
                    .transition(.opacity)                   // with a short crossfade
                    .scaleEffect(flicker ? 1.08 : 1.0)
                    .shadow(color: .orange.opacity(0.4), radius: flicker ? 18 : 10)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: flame)
                Text(verbatim: "\(shown)")
                    .font(.system(size: 88, weight: .heavy, design: .rounded))
                    .foregroundStyle(.orange)
                    .contentTransition(.numericText(value: Double(shown)))
                    .accessibilityHidden(true)
                Text(verbatim: unitWordUpper(unit))
                    .font(.headline).tracking(1.5).foregroundStyle(.secondary)
                Text(tr("Keep it going.")).font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(verbatim: emoji)
                    Text(verbatim: name).font(.subheadline)
                    Text(verbatim: "·").foregroundStyle(.secondary)
                    Text(tr("Best \(best)")).font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(name), \(streakPhrase(value, unit)), \(tr("Best \(best)"))"))
            .onAppear { setShown(value) }
            .onChange(of: value) { _, new in roll(to: new) }
        }
    }

    private func setShown(_ value: Int) { shown = value }

    private func roll(to value: Int) {
        guard !reduceMotion else { shown = value; return }   // Reduce Motion: jump to the final state
        withAnimation(.snappy(duration: 0.5)) { shown = value }
        withAnimation(.easeInOut(duration: 0.18)) { flicker = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            withAnimation(.easeInOut(duration: 0.22)) { flicker = false }
        }
    }
}
