import Foundation

/// The confirmation texts for leaving, removing and deleting (plan D4 and §4). Both languages are in Localizable.xcstrings.
enum SharingTexts {
    static var otherAccount: String { tr("This shared streak was made with a different iCloud account. Sign back in to that account to use it.") }
    static var leaveTitle: String { tr("Leave shared streak?") }
    static var leaveMessage: String {
        tr("Your results in this shared streak will be deleted. It keeps only an anonymous record of which days the flame grew.")
    }
    static var leaveOwnerNote: String { tr("You started this shared streak. The oldest member takes it over.") }
    static var leaveButton: String { tr("Leave") }

    static func removeTitle(_ name: String) -> String { tr("Remove \(name) from the shared streak?") }
    static var removeMessage: String {
        tr("They lose access as each person's phone catches up. Their results in this shared streak are deleted.")
    }
    static var removeButton: String { tr("Remove") }
    static var removalPending: String { tr("Removal pending") }

    static var endTitle: String { tr("End shared streak") }
    static var endMessage: String { tr("End the shared streak for everyone? Everyone keeps their own habits. The shared streak and its flame stop.") }

    static var deleteAllTitle: String { tr("Delete all my shared data") }
    static var deleteAllMessage: String {
        tr("This leaves every shared streak and deletes your shared data from iCloud. Copies other members already have on their phones can stay until their phones sync.")
    }

    static var removedNotice: String { tr("You were removed from this shared streak.") }
    static var endedNotice: String { tr("This shared streak has ended.") }
    static var forgetButton: String { tr("Remove from this phone") }

    static var deleteTitle: String { tr("Delete shared streak") }

    // Yes / No confirmations for every destructive group action: one short question naming the group.
    static func deleteQuestion(_ name: String) -> String { tr("Delete “\(name)”?") }
    static func leaveQuestion(_ name: String) -> String { tr("Leave “\(name)”?") }
    static func endQuestion(_ name: String) -> String { tr("End “\(name)”?") }
    static func forgetQuestion(_ name: String) -> String { tr("Remove “\(name)” from this phone?") }
    static var yes: String { tr("Yes") }
    static var no: String { tr("No") }
    static var inviteNeedsICloud: String { tr("Sign in to iCloud in Settings to invite people.") }
    static var inviteFailedTitle: String { tr("Could not invite") }
    static var iCloudFull: String {
        tr("Your iCloud storage is full. Free up a little space in Settings > [your name] > iCloud, then try again.")
    }
    static var copyDetails: String { tr("Copy details") }
    static var joinNeedsICloud: String { tr("Sign in to iCloud in Settings to join a shared streak.") }
    static func joinQuestion(_ person: String, _ streak: String) -> String { tr("Let \(person) join “\(streak)”?") }
    static var noInviteLinkInText: String { tr("There is no Fun Streak invite link in what you pasted.") }
    static var inviteLinkGone: String { tr("This invite link does not work any more. Ask for a new one.") }
    /// Keys sync through iCloud Keychain: leaving on another iPhone of the same Apple ID removes them here too (code review #24).
    static var lostKey: String { tr("This iPhone does not have the key for this shared streak. If you left it on another iPhone, remove it here. Otherwise ask for a new invite link to join again.") }
    static var photoNotAnImage: String { tr("This photo cannot be used. Try another one.") }
    static var photoNotSentYet: String { tr("Photo not sent yet. It goes out the next time you are online.") }
    static var oldInvite: String { tr("This invite is from an older version of Fun Streak. Ask for a new invite link.") }
    static var legacyFresh: String { tr("Together history with your partners starts fresh on the new sharing. Invite them again.") }
    static var schemaNotReady: String { tr("iCloud setup is not finished for this app version. Please update the app.") }
    static var migrationPendingNote: String {
        tr("It finishes when you are online. A shared streak you started also waits until its oldest member takes it over.")
    }
}
