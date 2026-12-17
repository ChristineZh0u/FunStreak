import MessageUI
import SwiftUI

/// Feed comments: the item, its comments (oldest first) and a composer. Campfire look, VoiceOver actions on every row.
struct FeedCommentsSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// The item as the Feed had it. The page shows `item` below: the same with today's copy of the post (after an edit or a delete).
    private let opened: FeedItem
    init(item: FeedItem) { opened = item }
    private var item: FeedItem {
        guard let p = opened.photo else { return opened }
        var i = opened
        i.photo = model.livePhoto(opened.streakID, name: p.name)
        return i
    }
    @State private var draft = ""
    @State private var notice: String?
    @State private var showRules = false
    @State private var reporting: FeedCommentRow?
    @State private var hiding: FeedCommentRow?
    @State private var deleting: FeedCommentRow?
    @State private var revealed = Set<String>()
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var openingPhoto = false

    private var rows: [FeedCommentRow] { model.comments(item) }
    private var count: Int { draft.count }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: Theme.Space.m) {
                        FeedPostHeader(item: item)
                        if let sub = FeedText.detail(item) { Text(verbatim: sub).font(.subheadline).foregroundStyle(Theme.textSecondary) }
                        if let photo = item.photo, let note = photo.caption { CaptionView(item: item, photo: photo, text: note) }
                        if let photo = item.photo, photo.showsImage {
                            FeedBigPhoto(item: item, photo: photo, height: 420, opening: $openingPhoto)
                        }
                        if item.kind == .checkin { FeedStreakChips(item: item) }
                        HStack(spacing: Theme.Space.l) {
                            Label(FeedText.likes(model.likers(item).count), systemImage: model.iLike(item) ? "heart.fill" : "heart")
                                .foregroundStyle(model.iLike(item) ? Theme.warn : Theme.textSecondary)
                            Label(FeedText.comments(rows.count), systemImage: "bubble.left").foregroundStyle(Theme.textSecondary)
                        }
                        .font(.subheadline.monospacedDigit())
                        .accessibilityElement(children: .combine)
                    }
                    .padding(.vertical, Theme.Space.s)
                }
                .campfireRow()
                Section {
                    if rows.isEmpty {
                        Text(tr("No comments yet. Say something kind.")).foregroundStyle(Theme.textSecondary)
                            .accessibilityIdentifier("comment-empty")
                    }
                    ForEach(rows) { row in commentRow(row) }
                } header: {
                    Text(tr("Comments (\(String(rows.count)))")).font(.headline).foregroundStyle(Theme.text).textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                }
                .campfireRow()
            }
            .campfireScreen()
            .navigationTitle(tr("Post details"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } }
                // My own post only: Edit caption, Change photo, Take back check-in, Delete post.
                if let photo = item.photo, item.isMe, MyPostMenu.applies(model, streakID: item.streakID, photo: photo) {
                    ToolbarItem(placement: .topBarLeading) { MyPostMenu(streakID: item.streakID, photo: photo) { dismiss() } }
                }
            }
            .safeAreaInset(edge: .bottom) { composer }
            .sheet(isPresented: $openingPhoto) { if let photo = item.photo { PhotoViewer(streakID: item.streakID, photo: photo).environmentObject(model) } }
            .sheet(isPresented: $showRules) {
                PhotoRulesSheet { model.acceptPhotoRules(); showRules = false; send() }
            }
            .sheet(item: $reporting) { row in
                ReportCommentSheet(row: row, item: item) {
                    model.hidePhotos(from: row.userID, name: model.commentAuthor(row, in: item.streakID))
                    reporting = nil
                }
                .environmentObject(model)
            }
            .alert(tr("Hide \(hiding.map { model.commentAuthor($0, in: item.streakID) } ?? "")?"), isPresented: Binding(get: { hiding != nil }, set: { if !$0 { hiding = nil } })) {
                Button(SharingTexts.yes, role: .destructive) {
                    if let r = hiding { model.hidePhotos(from: r.userID, name: model.commentAuthor(r, in: item.streakID)) }
                    hiding = nil
                }
                Button(SharingTexts.no, role: .cancel) { hiding = nil }
            } message: { Text(tr("You will not see their photos or comments in any shared streak on this phone.")) }
            .alert(tr("Delete this comment?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button(tr("Delete"), role: .destructive) { if let r = deleting { model.deleteComment(item, comment: r.id) }; deleting = nil }
                Button(tr("Cancel"), role: .cancel) { deleting = nil }
            } message: { Text(tr("It goes for everyone in the group.")) }
        }
        .presentationDetents([.large])
    }

    @ViewBuilder
    private func commentRow(_ row: FeedCommentRow) -> some View {
        let name = model.commentAuthor(row, in: item.streakID)
        let hidden = !row.mine && CommentFilter.blocks(row.text) && !revealed.contains(row.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PersonAvatar(avatar: row.mine ? model.myAvatar : model.avatar(user: row.userID), name: name, seed: row.userID, size: 28)
                Text(verbatim: name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                if row.pending { Label(tr("Not sent yet"), systemImage: "clock").font(.caption).foregroundStyle(Theme.textSecondary) }
                else { Text(verbatim: FeedText.ago(row.at)).font(.caption).foregroundStyle(Theme.textSecondary) }
                MoreMenu(identifier: "comment-more") { actions(row) }
            }
            if hidden {
                HStack {
                    Text(tr("Hidden comment")).foregroundStyle(Theme.textSecondary)
                    Button(tr("Show")) { revealed.insert(row.id) }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                }
            } else {
                Text(verbatim: row.text).font(.body).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: hidden ? "\(name), \(tr("Hidden comment"))" : "\(name), \(row.text)"))
        .accessibilityIdentifier("comment-row")
        .contextMenu { actions(row) }
        .accessibilityAction(named: Text(tr("Delete comment"))) { if row.mine { deleting = row } }
        .accessibilityAction(named: Text(tr("Report comment"))) { if !row.mine { reporting = row } }
        .accessibilityAction(named: Text(tr("Hide \(name)"))) { if !row.mine { hiding = row } }

    }

    @ViewBuilder
    private func actions(_ row: FeedCommentRow) -> some View {
        if row.mine {
            Button(role: .destructive) { deleting = row } label: { Label(tr("Delete comment"), systemImage: "trash") }
        } else {
            Button { reporting = row } label: { Label(tr("Report comment"), systemImage: "exclamationmark.bubble") }
            Button(role: .destructive) { hiding = row } label: { Label(tr("Hide \(model.commentAuthor(row, in: item.streakID))"), systemImage: "eye.slash") }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let notice { Text(verbatim: notice).font(.footnote.weight(.semibold)).foregroundStyle(Theme.warn) }
            // At the largest text sizes the field and Send stack, so neither is squeezed.
            (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s))
                                          : AnyLayout(HStackLayout(alignment: .bottom, spacing: Theme.Space.s))) {
                if !typeSize.isAccessibilitySize {
                    PersonAvatar(avatar: model.myAvatar, name: tr("You"), seed: "me", size: 36).padding(.bottom, 6)
                }
                TextField(tr("Add a comment"), text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .padding(Theme.Space.m)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(Theme.row))
                    .foregroundStyle(Theme.text)
                    .onChange(of: draft) { _, new in
                        if new.count > PublicStreakSync.commentMaxChars { draft = String(new.prefix(PublicStreakSync.commentMaxChars)) }
                        notice = nil
                    }
                    .accessibilityIdentifier("feed-comment-field")
                Button(tr("Send")) { attemptSend() }
                    .buttonStyle(.campfirePrimary)
                    .fixedSize()
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || !model.canComment(item))
                    .accessibilityIdentifier("feed-send")
            }
            HStack {
                if let why = model.socialBlock(item) { Text(verbatim: why).font(.caption).foregroundStyle(Theme.textSecondary) }
                Spacer()
                Text(verbatim: "\(count)/\(PublicStreakSync.commentMaxChars)").font(.caption.monospacedDigit()).foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel(Text(tr("\(count) of \(PublicStreakSync.commentMaxChars) characters")))
            }
        }
        .padding(Theme.Space.m)
        .background(Theme.page.ignoresSafeArea())
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)     // the composer must not take the whole screen from the comments
    }

    private func attemptSend() {
        if model.data.photoRulesAccepted { send() } else { showRules = true }
    }

    private func send() {
        switch model.sendComment(item, text: draft) {
        case .sent: draft = ""; notice = nil
        case .empty: break
        case let r: notice = r.message
        }
    }
}

/// Report a comment: a reason, and the reporter chooses whether the text goes along. Mail, or the share sheet without Mail.
struct ReportCommentSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let row: FeedCommentRow
    let item: FeedItem
    /// Set when the report is about a check-in note (it lives in the photo record), not a comment.
    var note: SharedPhoto? = nil
    let onSent: () -> Void
    @State private var reason = 0
    @State private var attach = true
    @State private var showMail = false
    @State private var showShare = false

    private var reasons: [String] { [tr("Nudity or sexual content"), tr("Violence or harm"), tr("Bullying or harassment"), tr("Something else")] }
    private var report: String {
        if let note { return model.captionReportBody(note, reason: reasons[reason], includeText: attach, streak: model.sharedStreak(item.streakID)) }
        return model.commentReportBody(row, item: item, reason: reasons[reason], includeText: attach)
    }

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
                    Toggle(tr("Include the comment so the developer can check"), isOn: $attach)
                        .accessibilityIdentifier("report-comment-attach")
                } footer: {
                    Text(tr("This sends this one comment to the developer. Without it, the report still asks for it to be removed. Reports are answered within 24 hours."))
                }
                .campfireRow()
                Section {
                    if MFMailComposeViewController.canSendMail() {
                        Button(tr("Send report")) { showMail = true }.buttonStyle(.campfirePrimary)
                    } else {
                        // The person is hidden only once the share sheet reports that the report was sent, not on the tap.
                        Button(tr("Send report")) { showShare = true }.buttonStyle(.campfirePrimary)
                        Text(verbatim: AppModel.supportEmail).font(.footnote).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                    }
                }
                .listRowBackground(Color.clear)
            }
            .campfireScreen()
            .navigationTitle(note == nil ? tr("Report comment") : tr("Report note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
            .sheet(isPresented: $showShare) {
                ActivitySheet(text: report) { sent in
                    showShare = false
                    if sent { onSent() }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showMail) {
                MailComposer(to: AppModel.supportEmail, subject: "Fun Streak comment report", body: report, attachment: nil) { sent in
                    showMail = false
                    if sent { onSent() }
                }
            }
        }
    }
}

/// The system share sheet, with the answer "was it sent" (a plain `ShareLink` cannot tell).
struct ActivitySheet: UIViewControllerRepresentable {
    let text: String
    let done: (Bool) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        vc.completionWithItemsHandler = { _, completed, _, _ in done(completed) }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
