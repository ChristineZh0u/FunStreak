import SwiftUI

/// The small "···" button. Report, Hide a person and Delete (own) live behind it on every post, comment and photo
/// (App Review 1.2 wants them one step away, not beside the content). VoiceOver: "More actions".
struct MoreMenu<Content: View>: View {
    var identifier = "more-actions"
    @ViewBuilder var content: Content

    var body: some View {
        Menu { content } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(tr("More actions")))
        .accessibilityIdentifier(identifier)
    }
}

/// Blur other people's photos until tapped: OFF by default (Settings > "Blur photos from others").
enum PhotoBlur {
    static let key = "blurOthersPhotos"
    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    /// Is this photo blurred right now? Only other people's, only when the switch is on, and not once revealed.
    static func blurred(mine: Bool, revealed: Bool, setting: Bool) -> Bool { setting && !mine && !revealed }
}

/// The "···" menu on a Feed card: Report photo, Report note, Hide the person. Only for other people's posts (nothing to
/// report on my own). Sheets belong to this view, so the card stays small.
struct FeedMoreMenu: View {
    /// Other people's posts only: nothing to report on my own.
    static func applies(_ item: FeedItem) -> Bool { !item.isMe && item.kind != .personal && item.userID != nil }

    @EnvironmentObject private var model: AppModel
    let item: FeedItem
    /// Owned by the card, so the card's VoiceOver actions (Report photo, Report note, Hide) open the same sheets.
    @Binding var reportingPhoto: Bool
    @Binding var reportingNote: Bool
    @Binding var confirmHide: Bool

    var body: some View {
        if FeedMoreMenu.applies(item), let user = item.userID {
            MoreMenu(identifier: "feed-more") {
                if let photo = item.photo, photo.showsImage {
                    Button { reportingPhoto = true } label: { Label(tr("Report photo"), systemImage: "exclamationmark.bubble") }
                }
                if let photo = item.photo, photo.caption != nil {
                    Button { reportingNote = true } label: { Label(tr("Report note"), systemImage: "exclamationmark.bubble") }
                }
                Button(role: .destructive) { confirmHide = true } label: { Label(tr("Hide \(item.name)"), systemImage: "eye.slash") }
            }
            .sheet(isPresented: $reportingPhoto) {
                if let photo = item.photo {
                    ReportPhotoSheet(streakID: item.streakID, photo: photo, image: model.photoThumb(item.streakID, photo)) {
                        model.hidePhotos(from: user, name: item.name)
                        reportingPhoto = false
                    }
                    .environmentObject(model)
                }
            }
            .sheet(isPresented: $reportingNote) {
                if let photo = item.photo, let text = photo.caption {
                    ReportCommentSheet(row: FeedCommentRow(id: photo.name, userID: photo.userID, text: text, at: Date(), mine: false, pending: false),
                                       item: item, note: photo) {
                        model.hidePhotos(from: user, name: item.name)
                        reportingNote = false
                    }
                    .environmentObject(model)
                }
            }
            .alert(tr("Hide \(item.name)?"), isPresented: $confirmHide) {
                Button(SharingTexts.yes, role: .destructive) { model.hidePhotos(from: user, name: item.name) }
                Button(SharingTexts.no, role: .cancel) {}
            } message: { Text(tr("You will not see their photos or comments in any shared streak on this phone.")) }
        }
    }
}
