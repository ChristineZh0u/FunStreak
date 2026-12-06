import CryptoKit
import Foundation

/// What happened when someone tapped Send.
enum CommentSendResult: Equatable {
    case sent, empty, filtered, itemLimit, tooFast, dayLimit, notMember

    var message: String? {
        switch self {
        case .sent, .empty: nil
        case .filtered: tr("This can't be posted.")
        case .itemLimit: tr("You have reached the limit of 5 comments on this item.")
        case .tooFast: tr("Wait a few seconds before the next comment.")
        case .dayLimit: tr("You have sent many comments today. Try again tomorrow.")
        case .notMember: tr("Sign in to iCloud in Settings to comment.")
        }
    }
}

/// Feed comments: the app side (docs/FEED_COMMENTS_PLAN.md).
extension AppModel {
    func comments(_ item: FeedItem) -> [FeedCommentRow] { publicSync?.comments(item.streakID, item: item.id) ?? [] }
    func commentCount(_ item: FeedItem) -> Int { publicSync?.commentCount(item.streakID, item: item.id) ?? 0 }
    func canComment(_ item: FeedItem) -> Bool { canLike(item) }

    /// Shown at once, sent right after (a failed send stays pending and is retried on the next sync).
    @MainActor
    func sendComment(_ item: FeedItem, text: String) -> CommentSendResult {
        guard let ps = publicSync, canComment(item) else { return .notMember }
        guard let clean = PublicStreakSync.cleanComment(text) else { return .empty }
        if CommentFilter.blocks(clean) { return .filtered }
        do {
            try ps.addComment(item.streakID, item: item.id, itemDay: item.day, text: clean)
        } catch let e as CommentError {
            switch e {
            case .empty: return .empty
            case .itemLimit: return .itemLimit
            case .tooFast: return .tooFast
            case .dayLimit: return .dayLimit
            case .notMember: return .notMember
            }
        } catch { return .notMember }
        objectWillChange.send()
        saveComments(item.streakID)
        return .sent
    }

    @MainActor
    func deleteComment(_ item: FeedItem, comment cid: String) {
        publicSync?.removeComment(item.streakID, comment: cid)
        objectWillChange.send()
        saveComments(item.streakID)
    }

    @MainActor
    private func saveComments(_ id: UUID) {
        guard let ps = publicSync else { return }
        Task { @MainActor [weak self] in await self?.withSharingGate { try? await ps.saveComments(id) } }
    }

    func commentAuthor(_ row: FeedCommentRow, in streak: UUID) -> String {
        guard let pub = sharedStreak(streak)?.pub else { return tr("Friend") }
        if row.userID == pub.myUserID { return tr("You") }
        return pub.roster.last { $0.userID == row.userID }.map { Limits.clean($0.name, max: 40) } ?? tr("Friend")
    }

    /// The report email: facts the developer needs to find and delete the record in CloudKit Console. Never a key.
    /// The text goes along only when the reporter leaves the switch on.
    func commentReportBody(_ row: FeedCommentRow, item: FeedItem, reason: String, includeText: Bool) -> String {
        let creator = SHA256.hash(data: Data(row.userID.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let tag = (try? publicSync?.streakKey(item.streakID, generation: sharedStreak(item.streakID)?.pub?.generation ?? 1))?.commentTag ?? ""
        let record = publicSync?.commentRecordNames[item.streakID]?[row.userID] ?? ""
        return """
        Fun Streak comment report
        Reason: \(reason)
        Comments record: \(record)
        Comment ID: \(row.id)
        Streak tag: \(tag)
        Creator (hash): \(creator)
        Item day: \(item.day)
        App: \(CloudErrorReport.appBuild)
        Text: \(includeText ? row.text : "(not attached)")
        """
    }
}
