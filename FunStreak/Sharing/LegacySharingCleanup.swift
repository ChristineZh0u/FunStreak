import Foundation

/// Plan B P7: one-time clean-up of the old CKShare shared streaks.
/// Step 1 (on this phone, at once): an old streak becomes local-only. My habit and streak stay; the other people, their
/// days and the together history go, with a note that it starts fresh on the new sharing.
/// Step 2 (in iCloud, once signed in): my own `ss-*` zones are deleted and the `ss-*` shares I accepted are left.
/// Old people-group zones are not touched (the groups migration owns them). CKSyncEngine owns its database
/// subscription; it stays for the groups migration and costs nothing when no zone changes.
enum LegacySharingCleanup {
    static let zonePrefix = "ss-"

    /// Returns true when something changed.
    @discardableResult
    static func convert(_ d: inout AppData) -> Bool {
        var changed = false
        var gone = Set<UUID>()
        for i in d.sharedStreaks.indices where d.sharedStreaks[i].cloud != nil && d.sharedStreaks[i].pub == nil {
            var s = d.sharedStreaks[i]
            gone.formUnion(s.members.filter { $0.memberID != AppData.meID }.map(\.memberID))
            s.members = s.members.filter { $0.memberID == AppData.meID }.map { m in
                var m = m; m.userID = nil; m.isCreator = true; return m
            }
            s.cloud = nil
            s.creatorUserID = nil
            s.ledger = []
            s.ownerLedger = nil
            s.legacyFresh = true
            d.sharedStreaks[i] = s
            changed = true
        }
        let stillUsed = Set(d.sharedStreaks.flatMap { $0.members.map(\.memberID) } + d.groups.flatMap { $0.members.map(\.memberID) })
        let drop = gone.subtracting(stillUsed)
        if !drop.isEmpty {
            d.results.removeAll { drop.contains($0.memberID) }
            d.exceptions.removeAll { $0.ownerID.map(drop.contains) ?? false }
        }
        return changed
    }

    /// My old shared-streak zones go; old shared-streak shares I accepted are left. Throws on the first failure, so
    /// the step runs again next time (deleting or leaving twice is fine).
    static func cleanCloud(_ backend: SharingBackend) async throws {
        let me = try await backend.currentUser()
        for z in try await backend.ownedZones() where z.name.hasPrefix(zonePrefix) { try await backend.deleteZone(z) }
        for z in await backend.visibleZones() where z.owner != me && z.name.hasPrefix(zonePrefix) { try await backend.leave(zone: z) }
    }
}

extension AppModel {
    /// Runs on each open until both steps are done (`AppData.legacySharingCleanup`: 0 to do, 1 phone done, 2 all done).
    @MainActor
    func cleanUpLegacySharing() async {
        if data.legacySharingCleanup < 1 {
            commit { d in
                LegacySharingCleanup.convert(&d)
                d.legacySharingCleanup = 1
            }
        }
        guard data.legacySharingCleanup < 2, let backend, cloudStatus == .available else { return }
        do {
            try await LegacySharingCleanup.cleanCloud(backend)
            commit { $0.legacySharingCleanup = 2 }
        } catch {
            // shortcut: no message; it tries again on the next open (offline, rate limit). Nothing is lost meanwhile.
        }
    }
}
