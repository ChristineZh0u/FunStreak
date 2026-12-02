import Foundation

/// The confirmation texts for leaving, removing and deleting (plan D4 and §4). Both languages are in Localizable.xcstrings.
enum SharingTexts {
    static var leaveTitle: String { tr("Leave group?") }
    static var leaveMessage: String {
        tr("Your results in this group will be deleted. The group keeps only an anonymous record of which days the flame grew.")
    }
    static var leaveOwnerNote: String { tr("You started this group. The oldest member takes it over.") }
    static var leaveButton: String { tr("Leave") }

    static func removeTitle(_ name: String) -> String { tr("Remove \(name) from the group?") }
    static var removeMessage: String {
        tr("They lose access as each person's phone catches up. Their results in this group are deleted.")
    }
    static var removeButton: String { tr("Remove") }
    static var removalPending: String { tr("Removal pending") }

    static var endTitle: String { tr("End group") }
    static var endMessage: String { tr("End the group for everyone? Everyone keeps their own habits. The group and its flame stop.") }

    static var deleteAllTitle: String { tr("Delete all my shared data") }
    static var deleteAllMessage: String {
        tr("This leaves every group and deletes your shared data from iCloud. Copies other members already have on their phones can stay until their phones sync.")
    }

    static var removedNotice: String { tr("You were removed from this group.") }
    static var endedNotice: String { tr("This group has ended.") }
    static var forgetButton: String { tr("Remove from this phone") }
}
