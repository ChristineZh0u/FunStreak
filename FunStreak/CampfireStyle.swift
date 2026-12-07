import SwiftUI

/// Cream rounded container.
struct CampfireCard<Content: View>: View {
    var radius: CGFloat = Theme.Radius.card
    /// An accent wash over the cream fill, with a matching edge (Feed milestones).
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: radius).fill(Theme.card)
                if let tint {
                    RoundedRectangle(cornerRadius: radius).fill(tint)
                    RoundedRectangle(cornerRadius: radius).strokeBorder(tint, lineWidth: 1.5)
                }
            }
    }
}

/// The same press effect for the round and plain buttons that do not use the campfire fill (hearts, check squares).
struct PressEffectStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct CampfireButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }
    var kind: Kind = .primary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = switch kind {
        case .primary: Theme.accent
        case .secondary: Theme.row
        case .destructive: Theme.danger.opacity(0.12)
        }
        let textColor: Color = switch kind {
        case .primary: .white
        case .secondary: Theme.text
        case .destructive: Theme.danger
        }
        configuration.label
            .font(Theme.Font.headline)
            .foregroundStyle(textColor)
            .padding(.vertical, Theme.Space.m)
            .padding(.horizontal, Theme.Space.l)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(fill))
            .opacity(configuration.isPressed ? 0.8 : 1)
            // One press effect for every button: a small shrink and a dim (no shrink with Reduce Motion), a light tap on primary ones.
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed && kind == .primary }
    }
}

extension ButtonStyle where Self == CampfireButtonStyle {
    static var campfirePrimary: CampfireButtonStyle { .init(kind: .primary) }
    static var campfireSecondary: CampfireButtonStyle { .init(kind: .secondary) }
    static var campfireDestructive: CampfireButtonStyle { .init(kind: .destructive) }
}

/// Emoji + short title + one optional button.
struct CampfireEmptyState: View {
    let emoji: String
    let title: String
    var buttonTitle: String?
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            Text(verbatim: emoji).font(.system(size: 48))
            Text(verbatim: title).font(Theme.Font.headline).foregroundStyle(Theme.text)
            if let buttonTitle {
                Button(buttonTitle, action: action).buttonStyle(.campfirePrimary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(Theme.Space.xl)
    }
}

struct SheetHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(verbatim: title).font(Theme.Font.title).foregroundStyle(Theme.text)
            if let subtitle {
                Text(verbatim: subtitle).font(Theme.Font.body).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The page title of a tab (Today, Feed, Settings): one font, one spot. Place it flush with the top safe area and
/// the screen's leading edge; it brings its own padding, so all three tabs line up.
struct CampfireHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    /// White with a soft shadow, over Today's campfire scene.
    var onScene = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.title.bold())
                    .foregroundStyle(onScene ? Color.white : Theme.text)
                    .lineLimit(1).minimumScaleFactor(0.55).truncationMode(.tail)      // one line: shrink, then cut (a 30-character name)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(verbatim: subtitle).font(.subheadline.weight(.semibold))
                        .foregroundStyle(onScene ? Color.white.opacity(0.92) : Theme.textSecondary)
                }
            }
            .shadow(color: onScene ? .black.opacity(0.35) : .clear, radius: 2, y: 1)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension CampfireHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, onScene: Bool = false) {
        self.init(title: title, subtitle: subtitle, onScene: onScene) { EmptyView() }
    }
}

extension View {
    /// Restyles a Form/List in place: page background, warm tint. Behavior is unchanged.
    func campfireScreen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.page.ignoresSafeArea())
            .tint(Theme.accent)
            .foregroundStyle(Theme.text)
    }

    /// Cream row background for Form/List rows.
    func campfireRow() -> some View {
        listRowBackground(Theme.row)
    }
}
