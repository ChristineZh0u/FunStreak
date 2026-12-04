import Foundation

extension AppModel {
    /// Why an invite could not start: the friendly line, and (for a real failure) the facts for "Copy details".
    struct InviteProblem: Equatable {
        var message: String
        /// One line under the message, e.g. "step: public save · CKError 15 serverRejectedRequest".
        var cause: String? = nil
        /// The plain-text report "Copy details" copies. No names, emails or phone numbers.
        var details: String? = nil
    }
    enum InviteStart { case link(JoinLink), problem(InviteProblem) }

    static func inviteProblem(_ error: Error) -> InviteProblem {
        InviteProblem(message: message(for: error), cause: CloudErrorReport.oneLine(error),
                      details: CloudErrorReport.text(error, build: CloudErrorReport.appBuild))
    }

    /// What "Invite people" does: the invite link when iCloud works, else a message to show. Never nothing.
    @MainActor
    func startInvite(sharedStreak id: UUID) async -> InviteStart {
        await refreshCloudStatus()
        guard canShare, publicSync != nil else { return .problem(InviteProblem(message: SharingTexts.inviteNeedsICloud)) }
        sharingError = nil
        do { return .link(try await publicInviteLink(id)) } catch { return .problem(Self.inviteProblem(error)) }
    }
}
