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
    @State private var showCamera = false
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

    private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
    private var empty: Bool { (imageData == nil && caption.trimmingCharacters(in: .whitespaces).isEmpty) || (needsName && NameRule.check(name) == nil) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    Text(tr("Add a photo or a few words?")).font(.title3.bold()).foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(isPersonal ? tr("Only you see this. It stays on this iPhone. You can skip it.")
                                    : tr("Only the people in this shared streak see it. You can skip this.")).font(.subheadline).foregroundStyle(Theme.textSecondary)
                    if let preview {
                        ZStack(alignment: .topTrailing) {
                            Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip))
                                .accessibilityLabel(Text(tr("Photo")))
                            Button { imageData = nil; self.preview = nil } label: {
                                Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.6)).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel(Text(tr("Remove photo")))
                        }
                    }
                    HStack(spacing: Theme.Space.s) {
                        if cameraAvailable {
                            Button { openCamera() } label: { Label(tr("Take photo"), systemImage: "camera").frame(maxWidth: .infinity) }
                                .buttonStyle(.campfireSecondary).accessibilityIdentifier("post-camera")
                        }
                        PhotosPicker(selection: $item, matching: .images) {
                            Label(tr("Choose photo"), systemImage: "photo.on.rectangle").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.campfireSecondary).accessibilityIdentifier("post-choose")
                    }
                    .disabled(working)
                    if needsName { NameField(name: $name) }
                    if !isPersonal, groups.count >= 2 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tr("Post to")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                            ForEach(groups) { g in
                                Toggle(isOn: Binding(get: { postTo.contains(g.id) },
                                                     set: { on in if on { postTo.insert(g.id) } else if postTo.count > 1 { postTo.remove(g.id) } })) {
                                    Text(verbatim: "\(g.goal.emoji) \(g.goal.name)").foregroundStyle(Theme.text)
                                }
                                .accessibilityIdentifier("post-to-\(g.goal.name)")
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(tr("A few words about today (optional)"), text: $caption, axis: .vertical)
                            .lineLimit(1...4)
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
                            Text(verbatim: "\(caption.count)/\(PublicStreakSync.captionMaxChars)").font(.caption.monospacedDigit())
                                .foregroundStyle(Theme.textSecondary)
                                .accessibilityLabel(Text(tr("\(caption.count) of \(PublicStreakSync.captionMaxChars) characters")))
                        }
                    }
                    if savedLocal {
                        Button(tr("OK")) { dismiss() }.buttonStyle(.campfirePrimary).accessibilityIdentifier("post-ok")
                    } else {
                        Button { attemptPost() } label: {
                            HStack(spacing: Theme.Space.s) {
                                if working { ProgressView().controlSize(.small).accessibilityHidden(true) }
                                Text(failed ? tr("Retry") : tr("Post"))
                            }
                        }
                            .buttonStyle(.campfirePrimary)
                            .accessibilityValue(working ? Text(tr("Sending")) : Text(verbatim: ""))
                            .disabled(empty || working)
                            .accessibilityIdentifier("post-send")
                        Button(tr("Skip")) { dismiss() }
                            .buttonStyle(.campfireSecondary)
                            .disabled(working)
                            .accessibilityIdentifier("post-skip")
                    }
                }
                .padding(Theme.Space.xl)
            }
            .background(Theme.page.ignoresSafeArea())
        }
        .presentationDetents([.large])
        .onAppear {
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
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { data in
                showCamera = false
                if let data { setImage(data) }
            }
            .ignoresSafeArea()
        }
        .alert(tr("Camera access is off"), isPresented: $cameraDenied) {
            Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("Turn on camera access for Fun Streak in Settings to take a photo.")) }
    }

    private func setImage(_ data: Data) {
        imageData = data
        preview = UIImage(data: data)
    }

    private func openCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: cameraDenied = true
        default: showCamera = true
        }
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
            case .posted: dismiss()
            case .savedOnPhone: savedLocal = true; notice = tr("Saved on this iPhone only.")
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
