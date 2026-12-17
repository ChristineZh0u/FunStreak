import PhotosUI
import SwiftUI

/// "···" (More actions) on MY post, on the post page and in the photo viewer: Edit caption, Change photo, Take back check-in,
/// and Delete post in red at the bottom. Never on a friend's post (their posts keep Report and Hide). Deleting the post keeps
/// the check-in and the streak; taking back the check-in is its own item with its own question.
struct MyPostMenu: View {
    @EnvironmentObject private var model: AppModel
    let streakID: UUID
    let photo: SharedPhoto
    /// The post is gone (deleted, or the check-in taken back): the screen showing it closes.
    var onGone: () -> Void = {}
    @State private var editingCaption = false
    @State private var changingPhoto = false
    @State private var confirmDelete = false
    @State private var confirmTakeBack = false

    static func applies(_ model: AppModel, streakID: UUID, photo: SharedPhoto) -> Bool {
        model.sharedStreak(streakID)?.pub?.myUserID == photo.userID
    }

    private var myHabit: Habit.ID? {
        model.sharedStreak(streakID)?.members.last { $0.memberID == AppData.meID && $0.leftDay == nil }?.habitID
    }
    /// Only today's check-in can be taken back (the same rule as the habit's own button).
    private var canTakeBack: Bool {
        guard let h = myHabit else { return false }
        return photo.day == model.dayKey(for: h) && model.isCompletedToday(habit: h)
    }

    var body: some View {
        MoreMenu(identifier: "my-post-more") {
            if model.canEditPost(photo.day) {
                Button { editingCaption = true } label: { Label(tr("Edit caption"), systemImage: "pencil") }
                Button { changingPhoto = true } label: { Label(tr("Change photo"), systemImage: "photo.on.rectangle") }
            }
            if canTakeBack {
                Button { confirmTakeBack = true } label: { Label(tr("Take back check-in"), systemImage: "arrow.uturn.backward") }
            }
            Divider()
            Button(role: .destructive) { confirmDelete = true } label: { Label(tr("Delete post"), systemImage: "trash") }
        }
        .sheet(isPresented: $editingCaption) { EditCaptionSheet(streakID: streakID, photo: photo).environmentObject(model) }
        .sheet(isPresented: $changingPhoto) { ChangePhotoSheet(streakID: streakID, photo: photo).environmentObject(model) }
        .alert(tr("Delete this post?"), isPresented: $confirmDelete) {
            Button(tr("Delete"), role: .destructive) { Task { await model.deleteMyPost(streakID, day: photo.day); onGone() } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("The check-in stays counted. Friends will no longer see it.")) }
        .alert(tr("Take back this check-in?"), isPresented: $confirmTakeBack) {
            Button(tr("Take back"), role: .destructive) { if let h = myHabit { model.toggleToday(habit: h); onGone() } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("This also deletes today's photo and note.")) }
    }
}

/// Several groups got this post: say once that a change goes to all of them.
private struct AllGroupsLine: View {
    @EnvironmentObject private var model: AppModel
    let streakID: UUID
    let day: LocalDay
    var body: some View {
        if model.myPostGroups(streakID, day: day).count > 1 {
            Text(tr("This changes the post in every group it was sent to.")).font(.footnote).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// Edit caption: at most 140 characters, the word filter like comments. The post time stays; an "edited" mark shows.
struct EditCaptionSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let streakID: UUID
    let photo: SharedPhoto
    @State private var text = ""
    @State private var working = false
    @State private var notice: String?

    private var max: Int { PublicStreakSync.captionMaxChars }
    /// A note-only post needs some text (an empty one would be a delete: that is Delete post).
    private var canSave: Bool { !working && (photo.showsImage || !text.trimmingCharacters(in: .whitespaces).isEmpty) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                TextField(tr("A few words about today (optional)"), text: $text, axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("edit-caption-field")
                    .onChange(of: text) { _, t in if t.count > max { text = String(t.prefix(max)) } }
                Text(verbatim: "\(text.count)/\(max)").font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityLabel(Text(tr("\(text.count) of \(max) characters")))
                AllGroupsLine(streakID: streakID, day: photo.day)
                if let notice { Text(verbatim: notice).font(.footnote).foregroundStyle(Theme.warn).accessibilityIdentifier("edit-notice") }
                Spacer()
            }
            .padding(Theme.Space.l)
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle(tr("Edit caption"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Save")) { save() }.disabled(!canSave).accessibilityIdentifier("edit-caption-save")
                }
            }
            .onAppear { text = photo.caption ?? "" }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        working = true
        Task {
            let r = await model.editMyPost(streakID, day: photo.day, caption: text)
            working = false
            notice = EditText.notice(r)
            if notice == nil || r == .notSentYet { dismiss() }
        }
    }
}

/// Change photo: retake with the camera (Dual by default), pick one from the library, or remove it (the note stays).
/// The new photo is prepared like a new post (one JPEG of about 150 KB, no location); the post time stays.
struct ChangePhotoSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let streakID: UUID
    let photo: SharedPhoto
    @State private var preview: UIImage?
    @State private var data: Data?
    @State private var item: PhotosPickerItem?
    @State private var cameraMode: CaptureMode?
    @State private var cameraDenied = false
    @State private var confirmRemove = false
    @State private var working = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Space.m) {
                    Group {
                        if let preview { Image(uiImage: preview).resizable().scaledToFit() }
                        else if photo.showsImage, let thumb = model.photoThumb(streakID, photo) { Image(uiImage: thumb).resizable().scaledToFit() }
                        else { Image(systemName: "photo").font(.largeTitle).foregroundStyle(Theme.textSecondary).frame(height: 160) }
                    }
                    .frame(maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card))
                    .accessibilityLabel(Text(preview == nil ? tr("Your photo") : tr("New photo")))
                    if MomentCamera.hasCamera {
                        Button { if MomentCamera.accessDenied { cameraDenied = true } else { cameraMode = .dual } } label: {
                            Label(tr("Retake"), systemImage: "camera").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.campfireSecondary).accessibilityIdentifier("change-photo-camera")
                    }
                    PhotosPicker(selection: $item, matching: .images) {
                        Label(tr("Choose photo"), systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.campfireSecondary).accessibilityIdentifier("change-photo-library")
                    // Removing the photo keeps the note; a post with no note is deleted with Delete post instead.
                    if photo.showsImage && photo.caption != nil {
                        Button(role: .destructive) { confirmRemove = true } label: {
                            Label(tr("Remove photo"), systemImage: "trash").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.campfireSecondary).accessibilityIdentifier("change-photo-remove")
                    }
                    AllGroupsLine(streakID: streakID, day: photo.day)
                    if let notice { Text(verbatim: notice).font(.footnote).foregroundStyle(Theme.warn).accessibilityIdentifier("edit-notice") }
                }
                .padding(Theme.Space.l)
            }
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle(tr("Change photo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Save")) { save(image: data, drop: false) }.disabled(data == nil || working)
                        .accessibilityIdentifier("change-photo-save")
                }
            }
            .onAppear {
                #if DEBUG
                // UI tests: the Simulator has no camera, and the library picker runs outside the app.
                if ProcessInfo.processInfo.arguments.contains("-changePhotoDemo"), data == nil, let art = UIImage(named: "hero-day") {
                    preview = art; data = art.jpegData(compressionQuality: 0.9)
                }
                #endif
            }
            .onChange(of: item) { _, new in
                guard let new else { return }
                Task {
                    defer { item = nil }
                    if let d = try? await new.loadTransferable(type: Data.self) { data = d; preview = UIImage(data: d) }   // memory only
                }
            }
            .fullScreenCover(item: $cameraMode) { mode in
                MomentCameraView(mode: mode) { shot in
                    cameraMode = nil
                    guard let shot else { return }
                    let image = DualPhotoCompositor.compose(back: shot.main, selfie: shot.selfie)
                    preview = image
                    data = image.jpegData(compressionQuality: 0.9)           // PhotoPrep fits it to about 150 KB on save
                }
            }
            .alert(tr("Camera access is off"), isPresented: $cameraDenied) {
                Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { Text(tr("Turn on camera access for Fun Streak in Settings to take a photo.")) }
            .alert(tr("Remove the photo?"), isPresented: $confirmRemove) {
                Button(tr("Remove photo"), role: .destructive) { save(image: nil, drop: true) }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { Text(tr("The note stays. Friends will no longer see the photo.")) }
        }
    }

    private func save(image: Data?, drop: Bool) {
        working = true
        Task {
            let r = await model.editMyPost(streakID, day: photo.day, caption: photo.caption, image: image, dropPhoto: drop)
            working = false
            notice = EditText.notice(r)
            if notice == nil || r == .notSentYet { dismiss() }
        }
    }
}

enum EditText {
    /// nil when it worked. A queued change is kept and sent later (the sheet closes); the rest stay open with the line.
    static func notice(_ r: AppModel.PostResult) -> String? {
        switch r {
        case .posted: nil
        case .notSentYet: tr("Could not send. It is saved and sends by itself when you are online, or tap Retry.")
        case .filtered: tr("This can't be posted.")
        case .notAnImage: SharingTexts.photoNotAnImage
        default: tr("Could not save. Try again.")
        }
    }
}
