import Foundation

/// Where this phone keeps its own data. `AppModel` is the real store; tests use a plain box.
protocol LocalStore: AnyObject {
    /// A copy of the data, safe to read from any thread.
    var snapshot: AppData { get }
    func update(_ change: (inout AppData) -> Void)
}

enum SharingError: Error, Equatable {
    case notShared
    case notOwner
    case notAMember
    case noGroupInfo
    case alreadyInGroup
    case notAGroupInvite     // a link that is not a shared-streak hub (for example an old group or door link)
    case groupFull
}

/// Leaves an old people-group in iCloud, for the migration only (plan §6.1). People-groups are gone from the app; this
/// is the one piece kept so the "Yes" in the migration question can still leave them cleanly. An owner deletes the hub
/// (other phones on older builds hand over as before); a member leaves it. It first checks iCloud can be reached, so an
/// offline phone keeps the group pending.
enum LegacyGroupLeaver {
    static func leave(_ r: RemoteGroup, backend: SharingBackend) async throws {
        try await backend.sync()
        try? await backend.deleteZone(r.myZone)
        for door in r.doorZones { try? await backend.deleteZone(door) }
        for inbox in r.inboxes ?? [] { try? await backend.deleteZone(inbox) }
        if let door = r.doorZone { try? await backend.leave(zone: door) }
        if let inbox = r.inbox { try? await backend.leave(zone: inbox) }
        for z in r.acceptedZones { try? await backend.leave(zone: z) }
        if let hub = r.hubZone {
            if r.role == .owner { try? await backend.deleteZone(hub) } else { try? await backend.leave(zone: hub) }
        }
    }
}
