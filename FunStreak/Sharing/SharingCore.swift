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
    case leaveNotConfirmed   // a zone is still visible after leaving it: try again later
}

/// Leaves an old people-group in iCloud, for the migration only (plan §6.1). People-groups are gone from the app; this
/// is the one piece kept so the "Yes" in the migration question can still leave them cleanly. Every step throws, so a
/// group is only dropped from the phone once iCloud really let go of it (review M5a #1). A zone that is already gone
/// counts as done, so a retry after a half-finished leave goes through.
///
/// An owner alone deletes the hub. An owner with other people hands over the way old builds expect (review M5a #6): a
/// CloudKit zone cannot change owner, so the old protocol's hand-off is "my zone and the hub go, the oldest member's
/// phone rebuilds the hub from its copy and announces it". The leave then waits (`finishHandOver`) until that new hub is
/// announced, nobody is left to take over, or `giveUpAfter` passed; only then are the others' zones left.
enum LegacyGroupLeaver {
    /// The record an old build writes into its own zone when it rebuilt a hub as the new owner.
    static let announceKind = "hubAnnounce"
    /// How long an owner's hand-off waits for the successor before the group is left anyway (same as `abandonAfter`).
    static let giveUpAfter: TimeInterval = 30 * 86_400

    enum Outcome: Equatable { case left, handingOver }

    /// True for an owner with at least one other approved person, who can take the group over.
    static func othersCanTakeOver(_ r: RemoteGroup) -> Bool {
        r.role == .owner && r.roster.contains { $0.userID != r.myUserID && $0.state == .approved }
    }

    static func leave(_ r: RemoteGroup, backend: SharingBackend) async throws -> Outcome {
        try await backend.sync()               // offline: throws before anything changes
        let handOver = othersCanTakeOver(r)
        try await gone { try await backend.deleteZone(r.myZone) }
        for door in r.doorZones { try await gone { try await backend.deleteZone(door) } }
        for inbox in r.inboxes ?? [] { try await gone { try await backend.deleteZone(inbox) } }
        if let door = r.doorZone { try await gone { try await backend.leave(zone: door) } }
        if let inbox = r.inbox { try await gone { try await backend.leave(zone: inbox) } }
        if !handOver { for z in r.acceptedZones { try await gone { try await backend.leave(zone: z) } } }
        if let hub = r.hubZone {
            if r.role == .owner { try await gone { try await backend.deleteZone(hub) } } else { try await gone { try await backend.leave(zone: hub) } }
        }
        // Check it worked: none of those zones may still be visible after a fresh fetch.
        try await backend.sync()
        var left = [r.myZone] + r.doorZones + (r.inboxes ?? []) + [r.doorZone, r.inbox, r.hubZone].compactMap { $0 }
        if !handOver { left += r.acceptedZones }
        let visible = Set(await backend.visibleZones())
        if left.contains(where: visible.contains) { throw SharingError.leaveNotConfirmed }
        return handOver ? .handingOver : .left
    }

    /// The owner's second step after a hand-off. True (and the others' zones are left) once a member announced a new
    /// hub, no other member's zone is visible any more, or the wait passed `giveUpAfter`. False: keep waiting.
    static func finishHandOver(_ r: RemoteGroup, since: Date, now: Date, backend: SharingBackend) async throws -> Bool {
        try await backend.sync()
        let visible = Set(await backend.visibleZones())
        let reachable = r.acceptedZones.filter(visible.contains)
        var announced = false
        for z in reachable where !announced {
            announced = await backend.records(in: z).contains { $0.kind == announceKind && $0.lastModifiedBy == z.owner }
        }
        guard announced || reachable.isEmpty || now.timeIntervalSince(since) >= giveUpAfter else { return false }
        for z in r.acceptedZones { try await gone { try await backend.leave(zone: z) } }
        return true
    }

    /// Runs one step; "the zone is already gone" is success.
    private static func gone(_ step: () async throws -> Void) async throws {
        do { try await step() } catch let e as BackendError { if case .zoneNotFound = e { return }; throw e }
    }
}
