import Foundation

/// Which leave / delete buttons a group screen shows. A pure rule, so every case is unit-tested and the view only draws.
enum GroupAction: Equatable {
    case delete            // nobody else is in: remove the group (and its iCloud data, and any pending invites)
    case leave             // others stay; an owner hands over to the oldest member
    case end               // owner with others: end it for everyone
    case removeFromPhone   // the group already ended (or I was removed): forget the read-only copy
}

enum GroupActions {
    /// - Parameters:
    ///   - role: my role, or nil for a local group that was never shared.
    ///   - acceptedOthers: other people who are in (approved, not left), not counting me.
    ///   - pendingInvites: people invited on the hub who have not joined yet. With nobody else in, they do not change the
    ///     choice: Delete also cancels their invites.
    ///   - ended: the group ended or I was removed; it is read-only on this phone.
    static func buttons(role: RemoteGroup.Role?, acceptedOthers: Int, pendingInvites: Int, ended: Bool) -> [GroupAction] {
        if ended { return [.removeFromPhone] }
        guard let role else { return [.delete] }                // local group
        if acceptedOthers == 0 { return [.delete] }              // I am the only one in (invites still pending are cancelled)
        return role == .owner ? [.leave, .end] : [.leave]
    }
}
