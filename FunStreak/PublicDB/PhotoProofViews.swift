import AVFoundation
import MessageUI
import PhotosUI
import SwiftUI
import UIKit

/// P9 screens (docs/PUBLIC_DB_PLAN.md 14.0, 14.9): add a photo after a check-in, see others' photos blurred until
/// tapped, report or hide. Campfire theme, en + zh-Hans.

/// "Add photo" / "Change photo" under my progress, once I checked in today. Camera only when the phone has one.
struct PhotoProofControls: View {
    @EnvironmentObject private var model: AppModel
    let streak: SharedStreak
    @State private var item: PhotosPickerItem?
    @State private var showRules = false
    @State private var pendingAction: (() -> Void)?
    @State private var showCamera = false
    @State private var cameraDenied = false
    @State private var working = false
    @State private var note = ""
    @State private var noteNotice: String?

    private var mine: SharedPhoto? { model.todayPhoto(streak, user: streak.pub?.myUserID) }
    private var currentNote: String { model.todayPost(streak, user: streak.pub?.myUserID)?.caption ?? "" }
    private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if let mine { PhotoThumb(streakID: streak.id, photo: mine, size: 64, blurred: false) }
            HStack(spacing: Theme.Space.s) {
                if model.data.photoRulesAccepted {
                    PhotosPicker(selection: $item, matching: .images) { label(tr("Choose photo"), "photo.on.rectangle") }
                        .buttonStyle(.campfireSecondary)
                        .accessibilityIdentifier("photo-choose")
                } else {
                    Button { ask { } } label: { label(tr("Choose photo"), "photo.on.rectangle") }
                        .buttonStyle(.campfireSecondary)
                        .accessibilityIdentifier("photo-choose")
                }
                if cameraAvailable {
                    Button { ask { openCamera() } } label: { label(tr("Take photo"), "camera") }
                        .buttonStyle(.campfireSecondary)
                        .accessibilityIdentifier("photo-camera")
                }
            }
            .disabled(working)
            Text(mine == nil ? tr("Add a photo to show your check-in (optional).")
                             : tr("Photo added. You can change it until the day ends."))
                .font(.caption).foregroundStyle(Theme.textSecondary)
            // A few words for today's check-in (edit later: change it, or clear it to remove it).
            TextField(tr("A few words about today (optional)"), text: $note, axis: .vertical)
                .lineLimit(1...3)
                .padding(Theme.Space.m)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(Theme.row))
                .foregroundStyle(Theme.text)
                .onChange(of: note) { _, new in
                    if new.count > PublicStreakSync.captionMaxChars { note = String(new.prefix(PublicStreakSync.captionMaxChars)) }
                    noteNotice = nil
                }
                .accessibilityIdentifier("note-field")
            HStack {
                if let noteNotice { Text(verbatim: noteNotice).font(.footnote.weight(.semibold)).foregroundStyle(Theme.warn) }
                Spacer()
                Text(verbatim: "\(note.count)/\(PublicStreakSync.captionMaxChars)").font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                Button(tr("Save note")) { ask { saveNote() } }
                    .buttonStyle(.campfireSecondary)
                    .disabled(working || note.trimmingCharacters(in: .whitespaces) == currentNote)
                    .accessibilityIdentifier("note-save")
            }
        }
        .onAppear { note = currentNote }
        .onChange(of: item) { _, new in
            guard let new else { return }
            working = true
            Task {
                defer { working = false; item = nil }
                // Loaded into memory only; never written to a file of ours in plain form (14.0 #6).
                if let data = try? await new.loadTransferable(type: Data.self) { await model.addPhoto(streak.id, data: data) }
            }
        }
        .sheet(isPresented: $showRules) {
            PhotoRulesSheet { model.acceptPhotoRules(); showRules = false; let a = pendingAction; pendingAction = nil; a?() }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { data in
                showCamera = false
                guard let data else { return }
                working = true
                Task { await model.addPhoto(streak.id, data: data); working = false }
            }
            .ignoresSafeArea()
        }
        .alert(tr("Camera access is off"), isPresented: $cameraDenied) {
            Button(tr("Open Settings")) { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text(tr("Turn on camera access for Fun Streak in Settings to take a photo.")) }
    }

    private func label(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).frame(maxWidth: .infinity)
    }

    /// The rules are shown once, before the first photo.
    private func ask(_ action: @escaping () -> Void) {
        if model.data.photoRulesAccepted { action() } else { pendingAction = action; showRules = true }
    }

    private func openCamera() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: cameraDenied = true
        default: showCamera = true
        }
    }

    private func saveNote() {
        working = true
        Task {
            let r = await model.post(streak.id, image: nil, caption: note)
            working = false
            switch r {
            case .posted: noteNotice = nil; note = currentNote
            case .filtered: noteNotice = tr("This can't be posted.")
            case .notAnImage, .notSentYet, .notMember: noteNotice = SharingTexts.photoNotSentYet
            case .needsName: noteNotice = tr("Type a name first. Other people see it.")
            case .savedOnPhone: noteNotice = tr("Saved on this iPhone only.")
            case .saveFailed: noteNotice = tr("Could not save. Tap Retry.")
            }
        }
    }
}

/// A small thumbnail, blurred until tapped (other people's photos), opening the full photo.
struct PhotoThumb: View {
    @EnvironmentObject private var model: AppModel
    let streakID: UUID
    let photo: SharedPhoto
    var size: CGFloat = 44
    var blurred = true
    @AppStorage(PhotoBlur.key) private var blurSetting = false
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Group {
                if let image = model.photoThumb(streakID, photo) {
                    Image(uiImage: image).resizable().scaledToFill().blur(radius: PhotoBlur.blurred(mine: !blurred, revealed: false, setting: blurSetting) ? 6 : 0)
                } else {
                    Image(systemName: "photo").foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tr("Photo")))
        .accessibilityIdentifier("photo-thumb")
        .sheet(isPresented: $open) { PhotoViewer(streakID: streakID, photo: photo).environmentObject(model) }
    }
}

/// The full photo: blurred until "Tap to view". Report and Hide for other people's photos.
struct PhotoViewer: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let streakID: UUID
    /// The post as it was opened; `live` is today's copy (after Edit caption or Change photo).
    let photo: SharedPhoto
    private var live: SharedPhoto { model.livePhoto(streakID, name: photo.name) ?? photo }
    @State private var image: UIImage?
    @State private var failed = false
    @State private var revealed = false
    @AppStorage(PhotoBlur.key) private var blurSetting = false
    @State private var reporting = false
    @State private var confirmHide = false
    @State private var saved = false
    @State private var saveNotice: String?
    @State private var saveDenied = false

    private var isMine: Bool { model.sharedStreak(streakID)?.pub?.myUserID == photo.userID }
    private var who: String {
        model.sharedStreak(streakID)?.members.last { $0.userID == photo.userID }?.name ?? tr("Friend")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: Theme.Space.l) {
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .blur(radius: PhotoBlur.blurred(mine: isMine, revealed: revealed, setting: blurSetting) ? 30 : 0)
                            .accessibilityLabel(Text(tr("Photo of \(who)")))
                        if PhotoBlur.blurred(mine: isMine, revealed: revealed, setting: blurSetting) {
                            Button(tr("Tap to view")) { revealed = true }
                                .buttonStyle(.campfirePrimary).fixedSize()
                                .accessibilityIdentifier("photo-reveal")
                        }
                    } else if failed {
                        Text(tr("The photo could not be opened. It may have been removed.")).foregroundStyle(Theme.textSecondary)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text(verbatim: "\(who) · \(DateText.shortDay(photo.day))").font(.footnote).foregroundStyle(Theme.textSecondary)
                if let note = live.caption, isMine || !blurSetting || revealed, isMine || !CommentFilter.blocks(note) {
                    Text(verbatim: note).font(.body).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
                }
                if image != nil && isMine {                              // my own photos only, never other people's
                    AsyncButton { await save() } label: {
                        Label(saved ? tr("Saved") : tr("Save to Photos"), systemImage: saved ? "checkmark.circle.fill" : "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.campfireSecondary)
                    .disabled(saved)
                    .accessibilityIdentifier("photo-save")
                    if let saveNotice { Text(verbatim: saveNotice).font(.footnote).foregroundStyle(Theme.warn) }
                }
            }
            .padding(Theme.Space.l)
            .background(Theme.page.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } }
                if isMine {
                    ToolbarItem(placement: .topBarLeading) { MyPostMenu(streakID: streakID, photo: live) { dismiss() } }
                } else {
                    ToolbarItem(placement: .topBarLeading) {
                        MoreMenu(identifier: "photo-more") {
                            Button { reporting = true } label: { Label(tr("Report photo"), systemImage: "exclamationmark.bubble") }
                            Button(role: .destructive) { confirmHide = true } label: { Label(tr("Hide photos from \(who)"), systemImage: "eye.slash") }
                        }
                    }
                }
            }
            .accessibilityAction(named: Text(tr("Report photo"))) { if !isMine { reporting = true } }
            // Loads again after Change photo (a new edit number).
            .task(id: live.rev) {
                guard live.showsImage else { image = nil; failed = true; return }
                image = await model.fullPhoto(streakID, live)
                failed = image == nil
            }
            .sheet(isPresented: $reporting) {
                ReportPhotoSheet(streakID: streakID, photo: photo, image: image) {
                    model.hidePhotos(from: photo.userID, name: who)          // hidden at once on this phone
                    reporting = false
                    dismiss()
                }
                .environmentObject(model)
            }
            .alert(tr("Can't save to Photos"), isPresented: $saveDenied) {
                Button(tr("Open Settings")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { Text(tr("Fun Streak is not allowed to add photos. Turn on Add Photos Only for Fun Streak in Settings.")) }
            .alert(tr("Hide photos from \(who)?"), isPresented: $confirmHide) {
                Button(SharingTexts.yes, role: .destructive) { model.hidePhotos(from: photo.userID, name: who); dismiss() }
                Button(SharingTexts.no, role: .cancel) {}
            } message: { Text(tr("You will not see their photos in any shared streak on this phone.")) }
        }
    }
}

extension PhotoViewer {
    /// Saves the sealed photo as it is (no new compression). A plain message when it is not allowed or fails.
    @MainActor
    fileprivate func save() async {
        saveNotice = nil
        guard let data = await model.fullPhotoData(streakID, photo) else { saveNotice = tr("Could not save the photo. Try again."); return }
        switch await model.saveToPhotos(data) {
        case .saved:
            saved = true
            UIAccessibility.post(notification: .announcement, argument: tr("Saved"))
        case .denied: saveDenied = true
        case .failed: saveNotice = tr("Could not save the photo. Try again.")
        }
    }
}

/// Report: a reason, and the reporter chooses whether the photo goes along. Mail, or the share sheet without Mail.
struct ReportPhotoSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let streakID: UUID
    let photo: SharedPhoto
    let image: UIImage?
    let onSent: () -> Void
    @State private var reason = 0
    @State private var attach = true
    @State private var showMail = false

    private var reasons: [String] { [tr("Nudity or sexual content"), tr("Violence or harm"), tr("Bullying or harassment"), tr("Something else")] }
    private var body_: String {
        let s = model.sharedStreak(streakID)
        return AppModel.reportBody(photo: photo, tag: s.map { model.photoTag($0, gen: photo.gen) } ?? "", reason: reasons[reason],
                                   version: CloudErrorReport.appBuild, note: attach ? photo.caption : nil)
    }
    private var attachment: Data? { attach ? image?.jpegData(compressionQuality: 0.8) : nil }

    var body: some View {
        NavigationStack {
            Form {
                Section(tr("Reason")) {
                    Picker(tr("Reason"), selection: $reason) {
                        ForEach(reasons.indices, id: \.self) { Text(verbatim: reasons[$0]).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                }
                .campfireRow()
                Section {
                    Toggle(tr("Attach the photo and note so the developer can look"), isOn: $attach)
                        .accessibilityIdentifier("report-attach")
                } footer: {
                    Text(tr("This sends this one photo to the developer. Without it, the report still asks for the photo to be removed. Reports are answered within 24 hours."))
                }
                .campfireRow()
                Section {
                    if MFMailComposeViewController.canSendMail() {
                        Button(tr("Send report")) { showMail = true }.buttonStyle(.campfirePrimary)
                    } else {
                        ShareLink(item: body_, subject: Text(verbatim: "Fun Streak photo report")) {
                            Text(tr("Send report")).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.campfirePrimary)
                        .simultaneousGesture(TapGesture().onEnded { onSent() })
                        Text(verbatim: AppModel.supportEmail).font(.footnote).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                    }
                }
                .listRowBackground(Color.clear)
            }
            .campfireScreen()
            .navigationTitle(tr("Report photo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
            .sheet(isPresented: $showMail) {
                MailComposer(to: AppModel.supportEmail, subject: "Fun Streak photo report", body: body_, attachment: attachment) { sent in
                    showMail = false
                    if sent { onSent() }
                }
            }
        }
    }
}

/// Shown once before the first photo (App Review 1.2).
struct PhotoRulesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onAccept: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    SheetHeader(title: tr("Shared streak rules"), subtitle: tr("Photos and comments are only for the people in this shared streak."))
                    CampfireCard {
                        VStack(alignment: .leading, spacing: Theme.Space.s) {
                            Text(tr("• No nudity, violence, hate, bullying or other objectionable content. None of it is tolerated.")).foregroundStyle(Theme.text)
                            Text(tr("• Anyone in the streak can report a photo or comment, or hide a person. The owner can remove people. Reports are answered within 24 hours.")).foregroundStyle(Theme.text)
                            Text(tr("• Photos and comments are sealed on your phone. Only the people in this shared streak can open them.")).foregroundStyle(Theme.text)
                            Text(tr("• By tapping I agree you accept these rules. Questions: \(AppModel.supportEmail)")).foregroundStyle(Theme.text)
                        }
                    }
                    Button(tr("I agree")) { onAccept() }.buttonStyle(.campfirePrimary).accessibilityIdentifier("photo-rules-agree")
                }
                .padding(Theme.Space.xl)
            }
            .background(Theme.page.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The camera, returning the photo in memory (JPEG of the taken image; stripped again by PhotoPrep).
struct CameraPicker: UIViewControllerRepresentable {
    let onDone: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onDone: (Data?) -> Void
        init(onDone: @escaping (Data?) -> Void) { self.onDone = onDone }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onDone((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9))
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}

/// How the mail screen ended. Only `.sent` and `.saved` close the screen that opened it; a cancel or a failure leaves the person
/// where they were, with the copy and share choices still there (a failed or cancelled compose used to close the whole report).
enum MailOutcome: Equatable {
    case sent, saved, cancelled, failed

    init(_ result: MFMailComposeResult, error: Error?) {
        if error != nil { self = .failed; return }
        switch result {
        case .sent: self = .sent
        case .saved: self = .saved
        case .cancelled: self = .cancelled
        default: self = .failed
        }
    }

    var closesTheReport: Bool { self == .sent || self == .saved }
}

struct MailComposer: UIViewControllerRepresentable {
    let to: String
    let subject: String
    let body: String
    let attachment: Data?
    let onResult: (MailOutcome) -> Void

    init(to: String, subject: String, body: String, attachment: Data?, onResult: @escaping (MailOutcome) -> Void) {
        self.to = to; self.subject = subject; self.body = body; self.attachment = attachment; self.onResult = onResult
    }

    /// The older call sites: true when it was sent or saved.
    init(to: String, subject: String, body: String, attachment: Data?, onDone: @escaping (Bool) -> Void) {
        self.init(to: to, subject: subject, body: body, attachment: attachment) { onDone($0.closesTheReport) }
    }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let m = MFMailComposeViewController()
        m.mailComposeDelegate = context.coordinator
        m.setToRecipients([to])
        m.setSubject(subject)
        m.setMessageBody(body, isHTML: false)
        if let attachment { m.addAttachmentData(attachment, mimeType: "image/jpeg", fileName: "photo.jpg") }
        return m
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onResult: (MailOutcome) -> Void
        init(onResult: @escaping (MailOutcome) -> Void) { self.onResult = onResult }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            onResult(MailOutcome(result, error: error))
        }
    }
}

/// Settings > Hidden people: everyone whose photos I hid, with Unhide (code review #19).
struct HiddenPeopleSection: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let people = model.hiddenPeople.users.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        if !people.isEmpty {
            Section {
                ForEach(people, id: \.key) { user, name in
                    HStack {
                        Text(verbatim: name.isEmpty ? tr("Friend") : name).foregroundStyle(Theme.text)
                        Spacer()
                        Button(tr("Unhide")) { model.setHidden(user, name: name, hidden: false) }
                            .accessibilityLabel(Text(tr("Unhide \(name.isEmpty ? tr("Friend") : name)")))
                    }
                }
            } header: {
                Text(tr("Hidden people")).foregroundStyle(Theme.textSecondary)
            } footer: {
                Text(tr("You do not see their photos in any shared streak.")).foregroundStyle(Theme.textSecondary)
            }
            .campfireRow()
        }
    }
}

/// Settings > About: contact, as App Review 1.2 asks.
struct AboutSection: View {
    var body: some View {
        Section {
            Link(destination: AppModel.supportURL) { Label(tr("Support"), systemImage: "questionmark.circle").foregroundStyle(Theme.text) }
            Link(destination: URL(string: "mailto:\(AppModel.supportEmail)")!) {
                Label(AppModel.supportEmail, systemImage: "envelope").foregroundStyle(Theme.text)
            }
        } header: {
            Text(tr("About")).foregroundStyle(Theme.textSecondary)
        } footer: {
            Text(tr("Reported photos are answered within 24 hours.")).foregroundStyle(Theme.textSecondary)
        }
        .campfireRow()
    }
}
