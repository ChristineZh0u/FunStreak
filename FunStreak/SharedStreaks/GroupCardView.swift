import SwiftUI

/// One group on Today > Groups: who, the group streak, who checked in, and one status line. Calm: the 🔥 / 💯 / ⌛
/// marks stay on the group page. The card opens the group page; a small check-in shows only while I still need to.
struct GroupCardView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    let group: TodayViewModel.GroupCard
    @State private var tapGate = TapGate()

    private var s: TodayViewModel.SharedCard { group.shared }
    private var h: TodayViewModel.HabitCard { group.habit }
    private static let maxAvatars = 6

    /// Still mine to do in this period (sleep: tonight not tapped yet).
    private var needsMyCheckIn: Bool {
        guard s.state != .ended else { return false }
        if [.limitUnder, .limitOver, .limitPaused, .limitNotStarted].contains(h.completion) { return false }
        if h.periodProgress != nil { return !h.doneToday && h.completion != .complete }
        return h.dueToday && h.completion == .incomplete
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NavigationLink(value: TodayRoute.shared(s.id)) {
                VStack(alignment: .leading, spacing: 12) {
                    let big = typeSize.isAccessibilitySize
                    let layout = big ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                    layout {
                        HStack(alignment: .top, spacing: 10) {
                            HabitTile(emoji: s.emoji, name: h.name, size: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: s.name).font(.headline).foregroundStyle(Theme.text).lineLimit(2)
                                Label(s.lines.count == 1 ? tr("1 member") : tr("\(group.members) members"), systemImage: "person.2.fill")
                                    .font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1).fixedSize(horizontal: true, vertical: false)

                            }
                            .layoutPriority(1)
                        }
                        if !big { Spacer(minLength: 4) }
                        streakBlock(big: big)
                    }
                    HStack(alignment: .center, spacing: 10) {
                        avatars
                        if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    }
                    statusPill
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: a11y))
            .accessibilityHint(Text(tr("Opens the group")))
            .accessibilityIdentifier("group-card")
            // My habit for this group: its own page (it used to sit inside the card's link and opened the group page again).
            NavigationLink(value: h.id) {
                HStack(spacing: 4) {
                    Text(tr("My habit")).font(.caption).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: h.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(tr("My habit: \(h.name)")))
            .accessibilityHint(Text(tr("Opens your habit")))
            .accessibilityIdentifier("group-card-my-habit")
            if let line = h.isSleep ? h.stateLine : nil {
                Text(verbatim: line).font(.footnote).foregroundStyle(Theme.textSecondary).accessibilityIdentifier("group-card-state")
            }
            if needsMyCheckIn { checkInRow }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Color("CreamRow")))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card)
            .stroke(group.status.tone == .safe ? Color("WarmGreen").opacity(0.6) : .clear, lineWidth: 1.5))
    }

    /// Fewer than 2 people count (or it ended / is unsupported): no flame.
    private var isPaused: Bool { if case .active = s.state { false } else if case .broken = s.state { false } else { true } }

    private func streakBlock(big: Bool) -> some View {
        VStack(alignment: big ? .leading : .center, spacing: 2) {
            Text(tr("Group streak")).font(.caption).foregroundStyle(Theme.textSecondary)
            Text(verbatim: StreakMark.groupText(togetherDuration(s.current, s.unit), streak: s.current, paused: isPaused))
                .font(.title2.weight(.heavy)).foregroundStyle(Color("WarmGreenText"))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(verbatim: bestPhrase(s.best, s.unit)).font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .accessibilityIdentifier("group-card-streak")
    }

    /// Each person as initials in a circle: a green check when they met this period, an empty ring when not.
    private var avatars: some View {
        let shown = Array(s.lines.prefix(Self.maxAvatars))
        return HStack(spacing: 6) {
            ForEach(shown) { line in
                MemberAvatar(avatar: line.isMe ? model.myAvatar : line.avatar, name: line.isMe ? model.selfLabel : line.name,
                             seed: line.id.uuidString, met: line.met, joining: line.kind == .joining)
            }
            if s.lines.count > Self.maxAvatars {
                Text(verbatim: "+\(s.lines.count - Self.maxAvatars)").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private var countText: String {
        let st = group.status
        return group.weekly ? tr("\(st.done) / \(st.of) on target") : tr("\(st.done) / \(st.of) checked in")
    }

    private var lineText: String? {
        let st = group.status
        switch st.tone {
        case .safe: return group.weekly ? tr("Streak safe this week!") : tr("Streak safe today!")
        case .needsMore, .atRisk:
            let n = st.more ?? 1
            return n == 1 ? tr("1 more to keep the streak!") : tr("\(n) more to keep the streak!")
        case .neutral:
            switch s.state {
            case .paused, .waiting: return tr("Paused: fewer than 2 people")
            case .ended: return tr("This shared streak has ended.")
            case .unsupported: return tr("Update the app to see this shared streak.")
            default: return nil
            }
        }
    }

    private var toneColors: (fg: Color, bg: Color, icon: String) {
        switch group.status.tone {
        case .safe: (Color("WarmGreenText"), Color("WarmGreen").opacity(0.18), "checkmark.circle.fill")
        case .needsMore: (Color("WarmBrown"), Color.yellow.opacity(0.28), "clock")
        case .atRisk: (Color.red, Color.red.opacity(0.12), "exclamationmark.triangle.fill")
        case .neutral: (Theme.textSecondary, Theme.textSecondary.opacity(0.10), "pause.circle")
        }
    }

    private var statusPill: some View {
        VStack(alignment: .leading, spacing: 6) {
            if group.status.of > 0 {
                Label(countText, systemImage: "person.2").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            }
            if let lineText {
                Label(lineText, systemImage: toneColors.icon)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(toneColors.fg)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Capsule().fill(toneColors.bg))
                    .accessibilityIdentifier("group-card-status")
            }
        }
    }

    private var checkInRow: some View {
        HStack {
            Spacer()
            Button(h.isSleep ? tr("Going to bed") : tr("Complete")) {
                guard tapGate.accept() else { return }
                model.toggleToday(habit: h.id)
            }
            .buttonStyle(.borderedProminent).tint(Color("WarmGreenText"))
            .accessibilityLabel(Text(verbatim: "\(h.isSleep ? tr("Going to bed") : tr("Complete")), \(h.name)"))
            .accessibilityIdentifier("group-card-checkin")
        }
    }

    private var a11y: String {
        let people = s.lines.map { l in
            let name = l.isMe ? model.selfLabel : l.name
            if l.kind == .joining {
                return l.pending == "joining" ? "\(name), \(tr("checked in")), \(sharedLineText(.joining, unit: l.unit))"
                                              : "\(name), \(sharedLineText(.joining, unit: l.unit))"
            }
            if l.pending == "ahead" { return "\(name), " + tr("checked in for tomorrow (their time)") }
            return l.met ? tr("\(name), checked in") : tr("\(name), not yet")
        }.joined(separator: "; ")
        return [s.name, tr("\(group.members) members"), h.name, tr("Group streak, \(togetherDuration(s.current, s.unit))"),
                bestPhrase(s.best, s.unit), group.status.of > 0 ? countText : nil, lineText, h.isSleep ? h.stateLine : nil, people].compactMap { $0 }.joined(separator: ". ")
    }
}

/// A person's picture (initials for an older build), with a small check badge when they checked in.
struct MemberAvatar: View {
    let avatar: Int?
    let name: String
    let seed: String
    let met: Bool
    var joining = false
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34

    var body: some View {
        PersonAvatar(avatar: avatar, name: name, seed: seed, size: size)
            .opacity(joining ? 0.4 : 1)
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    Circle().fill(met ? Color("WarmGreenText") : Color("CreamRow"))
                    Circle().stroke(met ? Color.white : Theme.textSecondary, lineWidth: 1.5)
                    if met { Image(systemName: "checkmark").font(.system(size: size * 0.24, weight: .heavy)).foregroundStyle(.white) }
                }
                .frame(width: size * 0.42, height: size * 0.42)
                .offset(x: 3, y: 3)
            }
            .accessibilityHidden(true)
    }
}

/// Today > Groups header text on the scene: "My Groups" and "3 groups · Daily streaks together".
struct GroupsHeroView: View {
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tr("My Groups")).font(.largeTitle.weight(.heavy)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                .accessibilityAddTraits(.isHeader)
            Label(subtitle, systemImage: "person.3.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("groups-hero")
    }
}
