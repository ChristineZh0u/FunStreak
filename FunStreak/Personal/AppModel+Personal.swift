import SwiftUI
import UIKit

/// Personal (non-shared) habit posts: a photo and/or a few words, stored only on this iPhone.
extension AppModel {
    /// Bumped whenever the posts change, so a card reloads its thumbnail.
    static var personalRev = 0

    func reloadPersonal() {
        Self.personalCache.removeAllObjects()
        Self.personalRev += 1
        personalIndex = personalStore.all()
    }

    func personalPost(habit: Habit.ID, day: LocalDay) -> PersonalPost? {
        personalIndex.first { $0.habitID == habit && $0.day == day }
    }

    /// Today's post for a habit, if any.
    func todayPersonal(_ habit: Habit.ID) -> PersonalPost? { personalPost(habit: habit, day: dayKey(for: habit)) }

    /// Saves or changes a post. `image` nil keeps the photo; `caption` is the note as it should be afterwards.
    /// The photo becomes a JPEG of about 150 KB with no EXIF (`PhotoPrep`, no HEIC so any app can open a saved copy).
    @MainActor
    func postPersonal(habit: Habit.ID, image: Data?, caption: String?) async -> PostResult {
        let day = dayKey(for: habit)
        let old = personalStore.post(habit: habit, day: day)
        let note = PublicStreakSync.cleanCaption(caption)
        var jpeg: Data? = old.flatMap { $0.hasImage ? personalStore.imageData(habit: habit, day: day) : nil }
        if let image {
            guard let prepared = try? await Task.detached(priority: .userInitiated, operation: { try PhotoPrep.prepare(image, allowHEIC: false) }).value
            else { return .notAnImage }
            jpeg = prepared.photo
        }
        do { try personalStore.save(habit: habit, day: day, image: jpeg, caption: note) } catch { return .saveFailed }
        reloadPersonal()
        return .posted
    }

    func deletePersonal(habit: Habit.ID, day: LocalDay) {
        personalStore.delete(habit: habit, day: day)
        reloadPersonal()
    }

    fileprivate static let personalCache = NSCache<NSString, UIImage>()
    private struct StoreBox: @unchecked Sendable { let store: PersonalPostStore }

    /// The photo of a personal post, decoded off the main thread and cached. `thumb` is the small Feed picture.
    func personalImage(_ p: PersonalPost, thumb: Bool) async -> UIImage? {
        guard p.hasImage else { return nil }
        let key = "\(p.id)#\(thumb)" as NSString
        if let hit = Self.personalCache.object(forKey: key) { return hit }
        let box = StoreBox(store: personalStore)
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = box.store.imageData(habit: p.habitID, day: p.day) else { return nil }
            // The limits are for the file on disk; `displayPixels` is the size it is decoded to (a small thumbnail, or screen size).
            guard let cg = SafeImage.decode(data, maxSide: PhotoLimits.maxPhotoPixels, maxArea: PhotoLimits.maxPhotoArea,
                                            displayPixels: thumb ? 256 : 1600) else { return nil }
            return UIImage(cgImage: cg)
        }.value
        if let image { Self.personalCache.setObject(image, forKey: key) }
        return image
    }

    func personalImageData(_ p: PersonalPost) -> Data? { personalStore.imageData(habit: p.habitID, day: p.day) }
}

/// A personal post in the Feed: "Only you", no likes or comments.
struct PersonalFeedCard: View {
    @EnvironmentObject private var model: AppModel
    let item: FeedItem
    @State private var open = false
    @State private var thumb: UIImage?

    private var post: PersonalPost? { item.personal }
    private var habit: Habit? { model.habit(item.streakID) }

    var body: some View {
        CampfireCard {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack(alignment: .top, spacing: Theme.Space.m) {
                    Text(verbatim: String(item.name.prefix(1)).uppercased()).font(.headline).foregroundStyle(Theme.text)
                        .frame(width: 40, height: 40).background(Circle().fill(Theme.row)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: FeedText.title(item)).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                        if let h = habit { Text(verbatim: "\(h.emoji) \(h.name)").font(.caption).foregroundStyle(Theme.textSecondary) }
                        Label(tr("Only you"), systemImage: "lock.fill").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                        if let t = FeedText.time(item, seen: model.data.feedFirstSeen) {
                            Text(verbatim: t).font(.caption2).foregroundStyle(Theme.textSecondary).accessibilityIdentifier("feed-time")
                        }
                    }
                    Spacer(minLength: 0)
                    if let post, post.hasImage {
                        Button { open = true } label: {
                            Group {
                                if let thumb { Image(uiImage: thumb).resizable().interpolation(.medium).scaledToFill() }
                                else { Theme.row }
                            }
                            .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain).accessibilityLabel(Text(tr("Photo")))
                        
                        .task(id: "\(post.id)#\(AppModel.personalRev)") { thumb = await model.personalImage(post, thumb: true) }
                    }
                }
                if let note = post?.caption { Text(verbatim: note).font(.body).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("feed-personal")
        .sheet(isPresented: $open) { if let post { PersonalPostViewer(post: post).environmentObject(model) } }
    }
}

/// The photo of a personal post, with Save to Photos (add only).
struct PersonalPostViewer: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let post: PersonalPost
    @State private var saved = false
    @State private var denied = false
    @State private var failed = false
    @State private var image: UIImage?

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Space.l) {
                if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: .infinity) }
                else if post.hasImage { ProgressView().frame(maxHeight: .infinity) }
                if let note = post.caption { Text(verbatim: note).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading) }
                Label(tr("Only you. It stays on this iPhone."), systemImage: "lock.fill").font(.footnote).foregroundStyle(Theme.textSecondary)
                AsyncButton {
                    guard let data = model.personalImageData(post) else { failed = true; return }
                    switch await model.saveToPhotos(data) {
                    case .saved: saved = true
                    case .denied: denied = true
                    case .failed: failed = true
                    }
                } label: {
                    Label(saved ? tr("Saved") : tr("Save to Photos"), systemImage: saved ? "checkmark.circle.fill" : "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .buttonStyle(.campfireSecondary).disabled(saved || !post.hasImage)
                if failed { Text(tr("Could not save the photo. Try again.")).font(.footnote).foregroundStyle(Theme.warn) }
            }
            .padding(Theme.Space.l)
            .task { image = await model.personalImage(post, thumb: false) }
            .background(Theme.page.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
            .alert(tr("Can't save to Photos"), isPresented: $denied) {
                Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { Text(tr("Fun Streak is not allowed to add photos. Turn on Add Photos Only for Fun Streak in Settings.")) }
        }
    }
}
