import SwiftUI

/// The parts a post shows in the Feed card and on the post page (Christine's design): who and when, the big photo (a dual
/// photo carries its selfie inset inside the one image), the poster's own streak and the group, and likes and comments.

/// Avatar, name, and "9:41 AM · 🌙 Sleep Early" under it.
struct FeedPostHeader: View {
    @EnvironmentObject private var model: AppModel
    let item: FeedItem
    var highlight = false

    private var streak: SharedStreak? { model.sharedStreak(item.streakID) }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Space.m) {
            if item.userID != nil || item.isMe {
                PersonAvatar(avatar: item.isMe ? model.myAvatar : model.avatar(user: item.userID), name: item.name,
                             seed: item.userID ?? "", size: 44)
            } else {
                Text(verbatim: String(item.name.prefix(1)).uppercased())
                    .font(.headline).foregroundStyle(Theme.text)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(highlight ? Theme.warn.opacity(0.2) : Theme.row))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.kind == .checkin ? item.name : FeedText.title(item))
                    .font(.headline).foregroundStyle(Theme.text)
                // A check-in names its group on the chip row below; other items name it here.
                Text(verbatim: FeedText.subline(item, time: FeedText.time(item, seen: model.data.feedFirstSeen),
                                                streak: item.kind == .checkin ? nil : streak))
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("feed-time")
            }
        }
    }
}

/// The photo, big. In the list the thumb shows first and the full photo loads when the card comes on screen (cached).
/// Other people's photos follow the blur switch; a tap opens the viewer (Tap to view, Report, Save for own photos).
struct FeedBigPhoto: View {
    @EnvironmentObject private var model: AppModel
    let item: FeedItem
    let photo: SharedPhoto
    var height: CGFloat = 360
    @Binding var opening: Bool
    @AppStorage(PhotoBlur.key) private var blurSetting = false
    @State private var full: UIImage?

    var body: some View {
        let blurred = PhotoBlur.blurred(mine: item.isMe, revealed: false, setting: blurSetting)
        Button { opening = true } label: {
            // Top-aligned fill: a dual photo's selfie sits top-left, so it always stays in the frame.
            Color.clear.frame(maxWidth: .infinity).frame(height: height)
                .overlay(alignment: .top) {
                    if let image = full ?? model.photoThumb(item.streakID, photo) {
                        Image(uiImage: image).resizable().scaledToFill()
                            .blur(radius: blurred ? 24 : 0)
                    } else {
                        Image(systemName: "photo").font(.largeTitle).foregroundStyle(Theme.textSecondary)
                            .frame(maxHeight: .infinity)
                    }
                }
                .background(Theme.row)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay {
                    if blurred { Label(tr("Tap to view"), systemImage: "eye").font(.subheadline.weight(.semibold)).foregroundStyle(.white) }
                }
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tr("Photo of \(item.name)")))
        .accessibilityHint(Text(blurred ? tr("Blurred. Double-tap to open it.") : tr("Opens the photo.")))
        .accessibilityIdentifier("feed-photo")
        .task(id: "\(photo.name)#\(photo.rev ?? 0)") {
            if let hit = model.cachedFullPhoto(item.streakID, photo) { full = hit; return }
            full = await model.fullPhoto(item.streakID, photo)
        }
    }
}

/// "🔥 12-day streak" (the poster's own streak) and the group's name.
struct FeedStreakChips: View {
    @EnvironmentObject private var model: AppModel
    let item: FeedItem

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            if let n = model.posterStreak(item), n > 0 {
                Text(verbatim: "🔥 " + streakPhrase(n, item.unit))
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
                    .accessibilityIdentifier("feed-streak-chip")
            }
            Spacer(minLength: 0)
            if let s = model.sharedStreak(item.streakID) {
                Label(s.goal.name, systemImage: "person.2.fill").font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
        }
    }
}

extension FeedText {
    /// "9:41 AM · 🌙 Sleep Early" (time, then the group's goal).
    static func subline(_ i: FeedItem, time: String?, streak: SharedStreak?) -> String {
        [time, streak.map { "\($0.goal.emoji) \($0.goal.name)" }].compactMap { $0 }.joined(separator: " · ")
    }
}

extension AppModel {
    /// The poster's own streak for the card's chip: mine from my habit, others' from their member record.
    func posterStreak(_ item: FeedItem) -> Int? {
        guard let s = sharedStreak(item.streakID) else { return nil }
        if item.isMe {
            guard let me = s.members.last(where: { $0.memberID == AppData.meID && $0.leftDay == nil }) else { return nil }
            return current(habit: me.habitID)
        }
        return item.userID.flatMap { s.feedMarks[$0]?.cur }
    }
}
