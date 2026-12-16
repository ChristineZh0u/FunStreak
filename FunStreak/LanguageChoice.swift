import SwiftUI

/// The very first screen of a fresh install: "Choose your language / 选择语言". One tap on English or 简体中文 sets the same
/// language as Settings > Language and goes on. Shown once; anyone who already has habits or shared streaks never sees it.
enum LanguageChoice {
    static let flagKey = "languageChosen"

    /// Which button is highlighted: the one matching the phone's language.
    static func preselected(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        (preferred.first ?? "").lowercased().hasPrefix("zh") ? .zhHans : .en
    }

    /// Show it on a fresh install only. `forced` is for the UI test; a UI-test seed otherwise skips it (the seeds are not fresh installs).
    static func shouldShow(chosen: Bool, hasData: Bool, forced: Bool, seeded: Bool) -> Bool {
        if forced { return true }
        if seeded { return false }
        return !chosen && !hasData
    }

    static var forced: Bool { ProcessInfo.processInfo.arguments.contains("-showLanguageChoice") }
    static var seeded: Bool { ProcessInfo.processInfo.arguments.contains("-uiTestSeed") }
}

struct LanguageChoiceView: View {
    let onChoose: (AppLanguage) -> Void
    private let pre = LanguageChoice.preselected()

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.xl) {
                FlameImage(state: .normal, size: 72).accessibilityHidden(true).padding(.top, Theme.Space.xl)
                // Both languages at once, because the person has not chosen one yet.
                Text(verbatim: "Choose your language\n选择语言")
                    .font(.title.bold()).multilineTextAlignment(.center).foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(Text(verbatim: "Choose your language. 选择语言"))
                VStack(spacing: Theme.Space.m) {
                    button(.en, title: "English")
                    button(.zhHans, title: "简体中文")
                }
            }
            .padding(Theme.Space.xl)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page.ignoresSafeArea())
        .accessibilityIdentifier("language-choice")
    }

    @ViewBuilder private func button(_ lang: AppLanguage, title: String) -> some View {
        let selected = lang == pre
        Button { onChoose(lang) } label: {
            Text(verbatim: title).font(.title2.weight(.semibold)).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 72)
                .foregroundStyle(selected ? Color.white : Theme.text)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(selected ? Theme.accent : Theme.row))
        }
        .buttonStyle(PressEffectStyle())
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(lang == .en ? "language-en" : "language-zh")
    }
}
