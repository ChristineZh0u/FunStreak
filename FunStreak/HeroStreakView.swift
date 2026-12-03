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

/// "Best: N days/weeks/..." for a card.
func bestPhrase(_ value: Int, _ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("Best: \(value) days")
    case .week: return tr("Best: \(value) weeks")
    case .month: return tr("Best: \(value) months")
    case .year: return tr("Best: \(value) years")
    }
}

/// "Personal Best: N days" for the hero pill.
func personalBestPhrase(_ value: Int, _ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("Personal Best: \(value) days")
    case .week: return tr("Personal Best: \(value) weeks")
    case .month: return tr("Personal Best: \(value) months")
    case .year: return tr("Personal Best: \(value) years")
    }
}

/// The hero over the scene: a campfire (the flame sprite on a pixel stone ring) on the left, and on the right the big
/// streak number with laurels and the Personal Best pill. The number counts up on completion.
struct HeroStreakView: View {
    let hero: TodayViewModel.Hero
    let reduceMotion: Bool
    /// The number shown; animates toward the real value so a completion rolls 27 -> 28.
    @State private var shown = 0
    @State private var flicker = false

    var body: some View {
        switch hero {
        case .none:
            HStack(alignment: .bottom, spacing: 16) {
                campfire(flame: nil)
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr("Light your first campfire")).font(.title2.weight(.heavy)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    Text(tr("Keep it going.")).font(.callout.weight(.semibold)).foregroundStyle(.white.opacity(0.9))
                }
                Spacer(minLength: 0)
            }
        case .streak(_, _, let name, let value, let unit, let best, let flame):
            HStack(alignment: .center, spacing: 8) {
                campfire(flame: flame)
                VStack(spacing: 4) {
                    Text(verbatim: "\(shown)")
                        .font(.system(size: 76, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color(red: 1, green: 0.95, blue: 0.82))
                        .shadow(color: Color("WarmBrown"), radius: 0, x: 2, y: 2)
                        .shadow(color: Color("WarmBrown"), radius: 0, x: -2, y: -2)
                        .shadow(color: Color("WarmBrown"), radius: 0, x: 2, y: -2)
                        .shadow(color: Color("WarmBrown"), radius: 0, x: -2, y: 2)
                        .shadow(color: .black.opacity(0.3), radius: 4, y: 4)
                        .contentTransition(.numericText(value: Double(shown)))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: "laurel.leading")
                        Text(verbatim: unitWordUpper(unit)).font(.headline.weight(.heavy)).tracking(1)
                        Image(systemName: "laurel.trailing")
                    }
                    .foregroundStyle(Color(red: 1, green: 0.88, blue: 0.55))
                    .shadow(color: Color("WarmBrown").opacity(0.9), radius: 1, y: 1)
                    HStack(spacing: 6) {
                        Image(systemName: "crown.fill").foregroundStyle(Color(red: 1, green: 0.78, blue: 0.25))
                        Text(verbatim: personalBestPhrase(best, unit)).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(Color("WarmBrown").opacity(0.55)))
                    .overlay(Capsule().stroke(Color(red: 1, green: 0.85, blue: 0.55), lineWidth: 1.5))
                    .lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(name), \(streakPhrase(value, unit)), \(personalBestPhrase(best, unit))"))
            .onAppear { shown = value }
            .onChange(of: value) { _, new in roll(to: new) }
        }
    }

    /// The fire on its stones. No flame (no habits yet): just the stones with a faint, unlit flame.
    private func campfire(flame: FlameState?) -> some View {
        ZStack(alignment: .bottom) {
            if let flame {
                FlameImage(state: flame, size: 128)
                    .id(flame)
                    .transition(.opacity)
                    .scaleEffect(flicker ? 1.08 : 1.0, anchor: .bottom)
                    .shadow(color: Color("FlameOrange").opacity(0.6), radius: flicker ? 22 : 14)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: flame)
                    .offset(y: 10)                               // the sprite has empty space at its foot
            } else {
                FlameImage(state: .normal, size: 56).opacity(0.35).saturation(0).padding(.bottom, 14)
            }
            StoneRing().frame(width: 140, height: 34).zIndex(1)
        }
        .frame(width: 150)
        .accessibilityHidden(true)
    }

    private func roll(to value: Int) {
        guard !reduceMotion else { shown = value; return }   // Reduce Motion: jump to the final state
        withAnimation(.snappy(duration: 0.5)) { shown = value }
        withAnimation(.easeInOut(duration: 0.18)) { flicker = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            withAnimation(.easeInOut(duration: 0.22)) { flicker = false }
        }
    }
}
