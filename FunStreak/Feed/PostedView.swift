import SwiftUI

/// "Posted!" after Share a Moment (Christine's design): the campfire scene with the ribbon, "You checked in for <habit>",
/// each group's streak with its flame, the post as friends see it, then View in Group and Back to Home.
struct PostedView: View {
    struct Result: Equatable {
        var habit: Habit?
        /// The groups it was posted to (empty: a personal post, only on this iPhone).
        var groups: [UUID]
        var image: UIImage?
        var caption: String
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let result: Result
    let onClose: () -> Void
    @State private var shown = false

    private var habitName: String { result.habit?.name ?? tr("your habit") }

    private var scene: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<9: "hero-morning"
        case 9..<17: "hero-day"
        case 17..<20: "hero-evening"
        default: "hero-nightlit"
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Theme.Space.l) {
                ZStack(alignment: .top) {
                    Image(scene).resizable().scaledToFill().frame(height: 240).clipped().accessibilityHidden(true)
                    VStack(spacing: -10) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(.white, Theme.accent)
                            .background(Circle().fill(.white).padding(4)).zIndex(1)
                        Text(tr("Posted!")).font(.system(size: 32, weight: .heavy, design: .rounded)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 28).padding(.vertical, 12)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color("Cream")))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color("WarmBrown").opacity(0.35), lineWidth: 2))
                            .accessibilityAddTraits(.isHeader)
                    }
                    .padding(.top, 36)
                    .scaleEffect(shown || reduceMotion ? 1 : 0.6)
                    .opacity(shown ? 1 : 0)
                }
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                Text(verbatim: tr("You checked in for \(habitName)!") + " \(result.habit?.emoji ?? "")")
                    .font(.title2.bold()).foregroundStyle(Theme.text).multilineTextAlignment(.center)
                    .accessibilityIdentifier("posted-title")
                streakCards
                postPreview
                VStack(spacing: Theme.Space.s) {
                    if let first = result.groups.first {
                        Button(tr("View in Group")) { model.openSharedID = first; onClose() }
                            .buttonStyle(.campfirePrimary).accessibilityIdentifier("posted-view-group")
                    }
                    Button(result.groups.isEmpty ? tr("Done") : tr("Back to Home")) { onClose() }
                        .buttonStyle(.campfireSecondary).accessibilityIdentifier("posted-home")
                }
            }
            .padding(Theme.Space.l)
        }
        .background(Theme.page.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            if reduceMotion { withAnimation(.easeIn(duration: 0.2)) { shown = true } }
            else { withAnimation(.spring(response: 0.45, dampingFraction: 0.6)) { shown = true } }
            UIAccessibility.post(notification: .announcement, argument: tr("Posted!"))
        }
    }

    /// The group streak of each group it went to (a personal post: the habit's own streak).
    @ViewBuilder private var streakCards: some View {
        let groups = result.groups.compactMap { model.sharedStreak($0) }
        if groups.isEmpty, let h = result.habit {
            streakCard(title: tr("Your streak"), text: StreakMark.groupText(streakPhrase(model.current(habit: h.id), .day), streak: model.current(habit: h.id), paused: false))
        }
        ForEach(groups) { s in
            let card = TodayViewModel.sharedCard(s, model: model)
            let paused: Bool = { if case .active = card.state { false } else if case .broken = card.state { false } else { true } }()
            streakCard(title: groups.count > 1 ? s.goal.name : tr("Group Streak"),
                       text: StreakMark.groupText(togetherDuration(card.current, card.unit), streak: card.current, paused: paused))
        }
    }

    private func streakCard(title: String, text: String) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            HStack(spacing: Theme.Space.s) {
                Image(systemName: "laurel.leading").font(.title).foregroundStyle(Theme.accent)
                Text(verbatim: text).font(.system(size: 30, weight: .heavy, design: .rounded)).foregroundStyle(Theme.accent)
                Image(systemName: "laurel.trailing").font(.title).foregroundStyle(Theme.accent)
            }
        }
        .padding(.vertical, Theme.Space.m).frame(maxWidth: .infinity)
        .background(Capsule().fill(Theme.warn.opacity(0.14)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("posted-streak")
    }

    /// My post as it looks in the Feed.
    private var postPreview: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.m) {
                PersonAvatar(avatar: model.myAvatar, name: tr("You"), seed: "me", size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("You")).font(.headline).foregroundStyle(Theme.text)
                    Text(tr("Just now")).font(.caption).foregroundStyle(Theme.textSecondary)
                }
            }
            if let image = result.image {
                Color.clear.aspectRatio(4 / 3, contentMode: .fit).frame(maxWidth: .infinity)
                    .overlay(alignment: .top) { Image(uiImage: image).resizable().scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel(Text(tr("Your photo")))
            }
            if !result.caption.isEmpty { Text(verbatim: result.caption).font(.body).foregroundStyle(Theme.text) }
        }
        .padding(Theme.Space.m)
        .background(RoundedRectangle(cornerRadius: 20).fill(Theme.row))
        .accessibilityIdentifier("posted-preview")
    }
}

extension PostedView.Result {
    static func == (a: Self, b: Self) -> Bool { a.habit?.id == b.habit?.id && a.groups == b.groups && a.caption == b.caption && a.image === b.image }
}
