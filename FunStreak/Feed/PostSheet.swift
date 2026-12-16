import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

/// The streak a check-in was just made in: opens the optional "photo or a few words" sheet.
struct PostPrompt: Identifiable, Equatable {
    let id: UUID
    /// Set when photos and notes cannot be used here: the sheet then says why instead of staying silent.
    var block: AppModel.PostBlock? = nil
    /// Set for a habit that is not in a shared streak: the post stays on this iPhone.
    var habit: Habit.ID? = nil
}

/// One plain line (and Open Settings for iCloud) where a photo or note would be offered.
struct PostBlockLine: View {
    let block: AppModel.PostBlock

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(verbatim: AppModel.postBlockText(block)).font(.footnote).foregroundStyle(Theme.textSecondary)
                .accessibilityIdentifier("post-block")
            if block == .noICloud {
                Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                    .font(.footnote.weight(.semibold)).frame(minHeight: 44)
            }
        }
    }
}

/// After a check-in where photos and notes are not available: the reason, once a day per streak.
struct PostBlockSheet: View {
    @Environment(\.dismiss) private var dismiss
    let block: AppModel.PostBlock

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Text(tr("Add a photo or a few words?")).font(.title3.bold()).foregroundStyle(Theme.text).multilineTextAlignment(.center)
            PostBlockLine(block: block)
            Button(tr("OK")) { dismiss() }.buttonStyle(.campfirePrimary)
        }
        .padding(Theme.Space.xl)
        .background(Theme.page.ignoresSafeArea())
        .presentationDetents([.medium])
    }
}

/// After a check-in on a habit in a shared streak: "Add a photo or a few words?" Optional and never in the way: Skip changes nothing.
/// One post per day per streak (a photo, a note of at most 140 characters, or both), sealed like every other record.
struct PostSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    enum Target { case shared(UUID), personal(Habit.ID) }
    let target: Target
    init(streakID: UUID) { target = .shared(streakID) }
    init(target: Target) { self.target = target }
    private var streakID: UUID { if case .shared(let id) = target { return id } else { return UUID() } }
    private var isPersonal: Bool { if case .personal = target { return true } else { return false } }
    @State private var caption = ""
    @State private var imageData: Data?
    @State private var preview: UIImage?
    @State private var item: PhotosPickerItem?
    @State private var cameraMode: CaptureMode?
    /// How the photo on screen was taken (the pill on the photo); Dual by default for the next shot.
    @State private var shotMode: CaptureMode = .dual
    @State private var posted: PostedView.Result?
    @State private var cameraDenied = false
    @State private var showRules = false
    @State private var working = false
    @State private var notice: String?
    @State private var failed = false
    @State private var savedLocal = false
    @State private var name = ""
    /// The groups this post goes to (a habit in several groups): all on the first time, remembered per habit.
    @State private var postTo: Set<UUID> = []
    private var myHabit: Habit.ID? {
        model.sharedStreak(streakID)?.members.last { $0.memberID == AppData.meID && $0.leftDay == nil }?.habitID
    }
    private var groups: [SharedStreak] { myHabit.map { model.sharedStreaks(linkedTo: $0) } ?? [] }

    /// A streak that was never invited to goes public with its first post, which needs a name other people can see.
    private var needsName: Bool { !isPersonal && !model.nameReady && (model.sharedStreak(streakID).map(model.isLocalOnly) ?? false) }

    private var cameraAvailable: Bool { MomentCamera.hasCamera }
    private var habit: Habit? {
        if case .personal(let id) = target { return model.habit(id) }
        return myHabit.flatMap { model.habit($0) }
    }
    private var empty: Bool { (imageData == nil && caption.trimmingCharacters(in: .whitespaces).isEmpty) || (needsName && NameRule.check(name) == nil) }

    var body: some View {
        NavigationStack {
            if let done = posted {
                PostedView(result: done) { dismiss() }
            } else {
                ScrollView { compose.padding(Theme.Space.l) }
                    .background(Theme.page.ignoresSafeArea())
                    .navigationTitle(tr("Share a Moment"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(tr("Cancel")) { dismiss() }.disabled(working).accessibilityIdentifier("post-skip")
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            if savedLocal {
                                Button(tr("OK")) { dismiss() }.accessibilityIdentifier("post-ok")
                            } else {
                                Button { attemptPost() } label: {
                                    HStack(spacing: 4) {
                                        if working { ProgressView().controlSize(.small).accessibilityHidden(true) }
                                        Text(failed ? tr("Retry") : tr("Post")).bold()
                                    }
                                }
                                .disabled(empty || working)
                                .accessibilityValue(working ? Text(tr("Sending")) : Text(verbatim: ""))
                                .accessibilityIdentifier("post-send")
                            }
                        }
                    }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-sharePhoto"), preview == nil,
               let demo = DemoSeed.photo(SharedPhoto(userID: "_me", day: model.todayKey, name: "demo-img-dual", gen: 1, createdAt: Date(), rev: 1,
                                                    caption: nil, hasImage: true)) {
                preview = demo; imageData = demo.jpegData(compressionQuality: 0.9); shotMode = .dual
                caption = "In bed early today 💤"
                if ProcessInfo.processInfo.arguments.contains("-postedDemo") {          // screenshots of Posted! (no real upload)
                    posted = PostedView.Result(habit: habit, groups: groups.isEmpty ? [streakID] : [groups[0].id], image: demo, caption: caption)
                }
            }
            #endif
            guard !isPersonal else { return }
            let off = Set((UserDefaults.standard.stringArray(forKey: PostTargets.key(myHabit)) ?? []).compactMap(UUID.init))
            let all = Set(groups.map(\.id))
            postTo = all.subtracting(off).isEmpty ? all : all.subtracting(off)
            if postTo.isEmpty { postTo = [streakID] }
        }
        .onChange(of: item) { _, new in
            guard let new else { return }
            Task {
                defer { item = nil }
                // In memory only; never written to a file of ours in plain form.
                if let data = try? await new.loadTransferable(type: Data.self) { setImage(data) }
            }
        }
        .sheet(isPresented: $showRules) { PhotoRulesSheet { model.acceptPhotoRules(); showRules = false; post() } }
        .fullScreenCover(item: $cameraMode) { mode in
            MomentCameraView(mode: mode) { shot in
                cameraMode = nil
                guard let shot else { return }
                let image = DualPhotoCompositor.compose(back: shot.main, selfie: shot.selfie)
                preview = image
                shotMode = shot.selfie != nil ? .dual : mode
                imageData = image.jpegData(compressionQuality: 0.9)        // PhotoPrep strips it and fits 150 KB on Post
            }
        }
        .alert(tr("Camera access is off"), isPresented: $cameraDenied) {
            Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("Turn on camera access for Fun Streak in Settings to take a photo.")) }
    }

    private func setImage(_ data: Data) {
        imageData = data
        preview = UIImage(data: data)
        shotMode = .photo
    }

    private func openCamera(_ mode: CaptureMode) {
        if MomentCamera.accessDenied { cameraDenied = true } else { cameraMode = mode }
    }

    /// The group rules come once, before the first post (App Review 1.2).
    private func attemptPost() {
        if isPersonal || model.data.photoRulesAccepted { post() } else { showRules = true }
    }

    private func post() {
        if needsName, !model.setDisplayName(name) { return }
        working = true
        Task {
            let r: AppModel.PostResult
            if case .personal(let habit) = target { r = await model.postPersonal(habit: habit, image: imageData, caption: caption) }
            else {
                // One check-in, one post: each chosen group gets its own sealed copy. The first problem is the one shown.
                let ids = groups.count >= 2 ? groups.map(\.id).filter { postTo.contains($0) } : [streakID]
                if groups.count >= 2 {
                    let off = groups.map(\.id).filter { !postTo.contains($0) }.map(\.uuidString)
                    UserDefaults.standard.set(off, forKey: PostTargets.key(myHabit))
                }
                var result = AppModel.PostResult.posted
                for id in ids {
                    let one = await model.post(id, image: imageData, caption: caption)
                    if one != .posted, result == .posted { result = one }
                }
                r = result
            }
            working = false
            UIAccessibility.post(notification: .announcement, argument: r == .posted || r == .savedOnPhone ? tr("Done") : tr("Could not send"))
            switch r {
            case .posted:
                let ids = isPersonal ? [] : (groups.count >= 2 ? groups.map(\.id).filter { postTo.contains($0) } : [streakID])
                posted = PostedView.Result(habit: habit, groups: ids, image: preview, caption: caption.trimmingCharacters(in: .whitespacesAndNewlines))
            case .savedOnPhone:
                if isPersonal {
                    posted = PostedView.Result(habit: habit, groups: [], image: preview, caption: caption.trimmingCharacters(in: .whitespacesAndNewlines))
                } else { savedLocal = true; notice = tr("Saved on this iPhone only.") }
            case .saveFailed: failed = true; notice = tr("Could not save. Tap Retry.")
            case .notSentYet:                                              // stays open: plain error and Retry (it also retries by itself)
                failed = true
                notice = tr("Could not send. It is saved and sends by itself when you are online, or tap Retry.")
            case .notMember: failed = true; notice = SharingTexts.inviteNeedsICloud
            case .needsName: notice = tr("Type a name first. Other people see it.")
            case .filtered: notice = tr("This can't be posted.")
            case .notAnImage: notice = SharingTexts.photoNotAnImage
            }
        }
    }
}

/// The note under a check-in, in the Feed and in the photo viewer. A note that matches the word list is hidden behind a tap
/// (for other people's notes); Report and Hide are in the menu and in the VoiceOver actions.
struct CaptionView: View {
    @EnvironmentObject private var model: AppModel
    let item: FeedItem
    let photo: SharedPhoto
    let text: String
    @State private var revealed = false
    @State private var reporting = false
    @State private var confirmHide = false

    private var mine: Bool { item.isMe }
    private var hidden: Bool { !mine && CommentFilter.blocks(text) && !revealed }

    var body: some View {
        Group {
            if hidden {
                HStack {
                    Text(tr("Hidden note")).foregroundStyle(Theme.textSecondary)
                    Button(tr("Show")) { revealed = true }.buttonStyle(.plain).foregroundStyle(Theme.accent).frame(minHeight: 44)
                }
            } else {
                Text(verbatim: text).font(.body).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: hidden ? tr("Hidden note") : "\(item.name): \(text)"))
        .accessibilityIdentifier("feed-caption")
        .contextMenu { if !mine { actions } }
        .accessibilityAction(named: Text(tr("Report note"))) { if !mine { reporting = true } }
        .accessibilityAction(named: Text(tr("Hide \(item.name)"))) { if !mine { confirmHide = true } }
        .sheet(isPresented: $reporting) {
            ReportCommentSheet(row: FeedCommentRow(id: photo.name, userID: photo.userID, text: text, at: Date(), mine: false, pending: false),
                               item: item, note: photo) {
                model.hidePhotos(from: photo.userID, name: item.name)
                reporting = false
            }
            .environmentObject(model)
        }
        .alert(tr("Hide \(item.name)?"), isPresented: $confirmHide) {
            Button(SharingTexts.yes, role: .destructive) { model.hidePhotos(from: photo.userID, name: item.name) }
            Button(SharingTexts.no, role: .cancel) {}
        } message: { Text(tr("You will not see their photos or comments in any shared streak on this phone.")) }
    }

    @ViewBuilder private var actions: some View {
        Button { reporting = true } label: { Label(tr("Report note"), systemImage: "exclamationmark.bubble") }
        Button(role: .destructive) { confirmHide = true } label: { Label(tr("Hide \(item.name)"), systemImage: "eye.slash") }
    }
}

/// Which groups a habit's posts go to, remembered on this iPhone (the ones switched off; a new group starts on).
enum PostTargets {
    static func key(_ habit: Habit.ID?) -> String { "postToOff.\(habit?.uuidString ?? "-")" }
}

extension PostSheet {
    /// Share a Moment (Christine's design): what it is for, the photo with Retake, the four ways to take it, the note, emoji.
    @ViewBuilder var compose: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            targetRow
            photoArea
            modeRow
            if needsName { NameField(name: $name) }
            VStack(alignment: .leading, spacing: 4) {
                TextField(tr("A few words about today (optional)"), text: $caption, axis: .vertical)
                    .lineLimit(2...5)
                    .padding(Theme.Space.m)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(Theme.row))
                    .foregroundStyle(Theme.text)
                    .onChange(of: caption) { _, new in
                        if new.count > PublicStreakSync.captionMaxChars { caption = String(new.prefix(PublicStreakSync.captionMaxChars)) }
                        notice = nil
                    }
                    .accessibilityIdentifier("post-caption")
                HStack {
                    if let notice { Text(verbatim: notice).font(.footnote.weight(.semibold)).foregroundStyle(savedLocal ? Theme.text : Theme.warn) }
                    Spacer()
                    Text(verbatim: "\(caption.count) / \(PublicStreakSync.captionMaxChars)").font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityLabel(Text(tr("\(caption.count) of \(PublicStreakSync.captionMaxChars) characters")))
                }
            }
            emojiRow
            Text(isPersonal ? tr("Only you see this. It stays on this iPhone. You can skip it.")
                            : tr("Only the people in your group see it. You can skip this."))
                .font(.footnote).foregroundStyle(Theme.textSecondary)
        }
        .disabled(working)
    }

    /// Which habit this is for, and the group or groups it goes to. With several groups, a switch for each.
    @ViewBuilder private var targetRow: some View {
        let shown = groups.isEmpty ? model.sharedStreak(streakID).map { [$0] } ?? [] : groups
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.m) {
                Text(verbatim: shown.first?.goal.emoji ?? habit?.emoji ?? "🔥").font(.largeTitle)
                    .frame(width: 56, height: 56).background(RoundedRectangle(cornerRadius: 14).fill(Theme.accent.opacity(0.14)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: isPersonal ? tr("Only me") : ListFormatter.localizedString(byJoining: shown.map(\.goal.name)))
                        .font(.headline).foregroundStyle(Theme.text).lineLimit(2)
                    Text(verbatim: "\(habit?.emoji ?? "") \(habit?.name ?? "") · \(tr("Check-in"))")
                        .font(.subheadline).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("post-target")
            if !isPersonal, groups.count >= 2 {
                Divider()
                Text(tr("Post to")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                ForEach(groups) { g in
                    Toggle(isOn: Binding(get: { postTo.contains(g.id) },
                                         set: { on in if on { postTo.insert(g.id) } else if postTo.count > 1 { postTo.remove(g.id) } })) {
                        Text(verbatim: "\(g.goal.emoji) \(g.goal.name)").foregroundStyle(Theme.text)
                    }
                    .tint(Theme.accent)
                    .accessibilityIdentifier("post-to-\(g.goal.name)")
                }
            }
        }
        .padding(Theme.Space.m)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.row))
    }

    /// One 3:4 frame: the photo (a dual photo has the selfie inside it), × to remove, Retake, and how it was taken.
    @ViewBuilder private var photoArea: some View {
        Color.clear.aspectRatio(3 / 4, contentMode: .fit).frame(maxWidth: .infinity)
            .overlay {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFill().accessibilityLabel(Text(tr("Your photo")))
                } else {
                    Button { if cameraAvailable { openCamera(shotMode == .photo ? .dual : shotMode) } } label: {
                        VStack(spacing: Theme.Space.s) {
                            Image(systemName: "camera.fill").font(.largeTitle)
                            Text(cameraAvailable ? tr("Take a moment") : tr("Choose a photo below")).font(.headline)
                        }
                        .foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("post-take")
                }
            }
            .background(Theme.row)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(alignment: .topTrailing) {
                if preview != nil {
                    Button { imageData = nil; preview = nil } label: {
                        Image(systemName: "xmark").font(.headline).foregroundStyle(Theme.text)
                            .frame(width: 36, height: 36).background(Circle().fill(.white.opacity(0.9)))
                            .frame(width: 44, height: 44)
                    }
                    .padding(8)
                    .accessibilityLabel(Text(tr("Remove photo")))
                    .accessibilityIdentifier("post-remove-photo")
                }
            }
            .overlay(alignment: .bottom) {
                if preview != nil {
                    HStack {
                        if cameraAvailable && shotMode != .photo {
                            Button { openCamera(shotMode) } label: { Label(tr("Retake"), systemImage: "arrow.triangle.2.circlepath") }
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("post-retake")
                        }
                        Spacer()
                        Label(shotMode.title, systemImage: shotMode.symbol).accessibilityLabel(Text(tr("Taken with \(shotMode.title)")))
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .labelStyle(.titleAndIcon)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(.black.opacity(0.35)))
                    .padding(12)
                }
            }
    }

    /// Dual, Front, Back (the camera) and Photo (the library).
    @ViewBuilder private var modeRow: some View {
        HStack(spacing: Theme.Space.s) {
            ForEach([CaptureMode.dual, .front, .back]) { m in
                Button { openCamera(m) } label: { modeLabel(m, selected: preview != nil && shotMode == m) }
                    .buttonStyle(.plain)
                    .disabled(!cameraAvailable)
                    .accessibilityAddTraits(preview != nil && shotMode == m ? .isSelected : [])
                    .accessibilityIdentifier("post-mode-\(m.rawValue)")
            }
            PhotosPicker(selection: $item, matching: .images) { modeLabel(.photo, selected: preview != nil && shotMode == .photo) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(preview != nil && shotMode == .photo ? .isSelected : [])
                .accessibilityIdentifier("post-choose")
        }
    }

    private func modeLabel(_ m: CaptureMode, selected: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: m.symbol).font(.title3)
            Text(verbatim: m.title).font(.caption.weight(.semibold))
        }
        .foregroundStyle(selected ? Theme.accent : Theme.text)
        .frame(maxWidth: .infinity, minHeight: 64)
        .background(RoundedRectangle(cornerRadius: 14).fill(selected ? Theme.accent.opacity(0.12) : Theme.row))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Theme.accent : .clear, lineWidth: 2))
    }

    /// The habit's emoji first, then a few more; a tap adds it to the note (no stickers, no effects).
    @ViewBuilder private var emojiRow: some View {
        let list = [habit?.emoji ?? "🔥"] + ["🔥", "⛰️", "☕️", "🌱", "🌙", "💪", "📚", "🎉"].filter { $0 != habit?.emoji }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                ForEach(list, id: \.self) { e in
                    Button {
                        let next = caption + e
                        if next.count <= PublicStreakSync.captionMaxChars { caption = next }
                    } label: {
                        Text(verbatim: e).font(.title2).frame(width: 52, height: 52)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.row))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(tr("Add \(e)")))
                }
            }
        }
        .accessibilityIdentifier("post-emoji-row")
    }
}
