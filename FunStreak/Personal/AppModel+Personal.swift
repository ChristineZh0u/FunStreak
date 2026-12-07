import SwiftUI
import UIKit

/// Personal (non-shared) habit posts: a photo and/or a few words, stored only on this iPhone.
extension AppModel {
    func reloadPersonal() { personalIndex = personalStore.all() }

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
        do { try personalStore.save(habit: habit, day: day, image: jpeg, caption: note) } catch { return .notSentYet }
        reloadPersonal()
        return .posted
    }

    func deletePersonal(habit: Habit.ID, day: LocalDay) {
        personalStore.delete(habit: habit, day: day)
        reloadPersonal()
    }

    func personalImage(_ p: PersonalPost) -> UIImage? {
        guard p.hasImage, let data = personalStore.imageData(habit: p.habitID, day: p.day),
              let cg = SafeImage.decode(data, maxSide: PhotoLimits.maxPhotoPixels, maxArea: PhotoLimits.maxPhotoArea, displayPixels: 1600) else { return nil }
        return UIImage(cgImage: cg)
    }

    func personalImageData(_ p: PersonalPost) -> Data? { personalStore.imageData(habit: p.habitID, day: p.day) }
}

/// A personal post in the Feed: "Only you", no likes or comments.
struct PersonalFeedCard: View {
    @EnvironmentObject private var model: AppModel
    let item: FeedItem
    @State private var open = false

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
                    }
                    Spacer(minLength: 0)
                    if let post, post.hasImage, let image = model.personalImage(post) {
                        Button { open = true } label: {
                            Image(uiImage: image).resizable().interpolation(.medium).scaledToFill().frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain).accessibilityLabel(Text(tr("Photo")))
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

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Space.l) {
                if let image = model.personalImage(post) { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: .infinity) }
                if let note = post.caption { Text(verbatim: note).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading) }
                Label(tr("Only you. It stays on this iPhone."), systemImage: "lock.fill").font(.footnote).foregroundStyle(Theme.textSecondary)
                Button {
                    Task {
                        guard let data = model.personalImageData(post) else { failed = true; return }
                        switch await model.saveToPhotos(data) {
                        case .saved: saved = true
                        case .denied: denied = true
                        case .failed: failed = true
                        }
                    }
                } label: {
                    Label(saved ? tr("Saved") : tr("Save to Photos"), systemImage: saved ? "checkmark.circle.fill" : "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .buttonStyle(.campfireSecondary).disabled(saved || !post.hasImage)
                if failed { Text(tr("Could not save the photo. Try again.")).font(.footnote).foregroundStyle(Theme.warn) }
            }
            .padding(Theme.Space.l)
            .background(Theme.page.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
            .alert(tr("Can't save to Photos"), isPresented: $denied) {
                Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { Text(tr("Fun Streak is not allowed to add photos. Turn on Add Photos Only for Fun Streak in Settings.")) }
        }
    }
}
