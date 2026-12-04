import CloudKit
import Foundation
import UIKit

/// The app side of iCloud sharing (shared streaks). It owns a `SharedStreakSharing`, keeps it in step with the screen, and turns its errors into
/// short messages. Real CloudKit is behind `SharingBackend`; tests give `AppModel` the in-memory fake.
extension AppModel {
    // MARK: LocalStore (the sharing code reads and writes the data through these)

    var snapshot: AppData { Thread.isMainThread ? data : DispatchQueue.main.sync { data } }

    func update(_ change: (inout AppData) -> Void) {
        if Thread.isMainThread { commit(change) } else { DispatchQueue.main.sync { commit(change) } }
    }

    // MARK: Start

    var cloudEnabled: Bool { backend != nil }

    /// The name other people see. The person types it in Settings or when they share or join; it is never taken from the
    /// device name, which on iOS 16+ is a generic model name and otherwise leaks a real first name (review point 36).
    var displayName: String {
        let saved = UserDefaults.standard.string(forKey: "displayName")?.trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? tr("Me") : saved
    }

    var hasChosenName: Bool {
        !(UserDefaults.standard.string(forKey: "displayName")?.trimmingCharacters(in: .whitespaces) ?? "").isEmpty
    }

    func startSharing() {
        if let publicStore {
            publicSync = PublicStreakSync(store: publicStore, local: self, keys: keyStore, now: { [weak self] in self?.currentTime ?? Date() },
                                          timeZone: Calendar.current.timeZone, displayName: { [weak self] in self?.displayName ?? "Friend" })
        }
        guard let backend else { return }
        sharedSharing = SharedStreakSharing(backend: backend, store: self, now: { [weak self] in self?.currentTime ?? Date() },
                                            timeZone: Calendar.current.timeZone, displayName: { [weak self] in self?.displayName ?? "Friend" })
        updatesTask = Task { [weak self] in
            for await update in backend.updates { await self?.handle(update) }
        }
    }

    @MainActor
    func onBecameActive() async {
        retryLoadIfNeeded()
        refresh()
        prepareGroupsMigration()
        await resumeGroupsMigration()
        settleExpiredExceptions()
        await refreshCloudStatus()
        await syncGroups(force: true)
        // An invitation accepted before the app closed, with no answer yet: offer the join sheet again.
        if pendingSharedJoin == nil, let shared = sharedSharing, let first = await shared.unansweredInvites().first {
            pendingSharedJoin = first
        }
    }

    @MainActor
    func refreshCloudStatus() async {
        guard let backend else {
            // Public DB only (tests): signed in when the store knows a user.
            if let publicStore { cloudStatus = (try? await publicStore.currentUser()) != nil ? .available : .noAccount }
            else { cloudStatus = .unavailable }
            return
        }
        switch await backend.accountStatus() {
        case .available: cloudStatus = .available
        case .noAccount: cloudStatus = .noAccount
        case .restricted: cloudStatus = .restricted
        case .unavailable: cloudStatus = .unavailable
        }
    }

    // MARK: Syncing

    @MainActor
    func handle(_ update: SyncUpdate) async {
        switch update {
        case .recordsChanged, .zonesRemoved:
            await syncGroups()
        case .accountChanged(let current):
            // Keep only the groups that belong to the account now signed in. A first launch or a restore keeps its
            // own groups; a real switch drops the other account's (review point 16).
            purgeSharedGroups(keeping: current)
            await refreshCloudStatus()
        }
    }

    /// Fetches, acts on what others wrote, publishes mine. Skips quickly if it just ran, so our own writes do not loop.
    @MainActor
    func syncGroups(force: Bool = false) async {
        if !force, let last = lastSyncAt, currentTime.timeIntervalSince(last) < 2 { return }
        if !sharingBusy { await syncPublicStreaks() }                    // Plan B streaks (public DB)
        guard let shared = sharedSharing, data.sharedStreaks.contains(where: { $0.cloud != nil }) else { lastSyncAt = currentTime; refresh(); return }
        if sharingBusy { return }
        sharingBusy = true
        defer { sharingBusy = false; lastSyncAt = currentTime }
        do {
            let failures = try await shared.reconcileAll()
            // A transient failure (network, rate limit) is not shown: it clears on its own (review point 24).
            let real = failures.values.first { ($0 as? BackendError)?.isTransient != true }
            sharingError = real.map(Self.message(for:))
        } catch let e as BackendError where e.isTransient || e == .notSignedIn {
            sharingError = nil
        } catch {
            sharingError = Self.message(for: error)
        }
        refresh()    // finished shared periods are written to the ledger
    }

    /// After a local change, send it soon (not on every tap).
    func scheduleSharingSync() {
        guard (sharedSharing != nil && data.sharedStreaks.contains(where: { $0.cloud != nil })) || (publicSync != nil && hasPublicStreaks) else { return }
        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { await self?.syncGroups(force: true) }
        }
    }

    /// Drops shared groups that belong to a different iCloud account than `keeping`, and the other people's results in
    /// them. A group whose `myUserID` matches the current account is kept. My own habits and results always stay.
    func purgeSharedGroups(keeping current: UserID? = nil) {
        commit { d in
            let doomed = d.groups.filter { g in g.remote != nil && g.remote?.myUserID != current }
            guard !doomed.isEmpty || d.sharedStreaks.contains(where: { $0.cloud.map { $0.myUserID != current } ?? false }) else { return }
            let others = Set(doomed.flatMap { $0.members.map(\.memberID) }).subtracting([AppData.meID])
            let doomedIDs = Set(doomed.map(\.id))
            // Shared streaks of another iCloud account go too (review M4b #14); local-only ones stay.
            d.sharedStreaks.removeAll { $0.cloud.map { $0.myUserID != current } ?? false }
            d.groups.removeAll { doomedIDs.contains($0.id) }
            let stillUsed = Set(d.groups.flatMap { $0.members.map(\.memberID) })
            d.results.removeAll { others.contains($0.memberID) && !stillUsed.contains($0.memberID) }
        }
    }

    // MARK: Actions for the screens

    static func message(for error: Error) -> String {
        if let step = error as? StepFailure { return message(for: step.error) }
        // A raw CloudKit error (or a partial failure with a full iCloud inside) gets the same words as the mapped one.
        if error is CKError { return message(for: CKErrorMapper.map(error)) }
        switch error {
        case BackendError.offline, BackendError.rateLimited: return tr("You are offline. Try again when you are back online.")
        case BackendError.quota: return SharingTexts.iCloudFull
        case BackendError.schemaNotReady: return SharingTexts.schemaNotReady
        case BackendError.notInvited:
            return tr("This invitation is for someone else. Ask the group owner to invite you.")
        case BackendError.invalidShareURL, SharingError.noGroupInfo, SharingError.notAGroupInvite:
            return tr("This link does not work any more. Ask for a new one.")
        case BackendError.lookupFailed:
            return tr("This person isn't using iCloud with that email or phone. Try another one.")
        case PublicSyncError.inviteNotFound: return SharingTexts.inviteLinkGone
        case PublicSyncError.alreadyMember: return tr("You are already in this shared streak.")
        case PublicSyncError.full: return tr("A shared streak can have up to 9 people.")
        case PublicSyncError.declined: return tr("The owner did not let you in.")
        case PublicSyncError.noKeys: return SharingTexts.lostKey
        case PublicSyncError.notOwner: return tr("Only the owner can do this.")
        case SharingError.groupFull: return tr("A group can have up to 20 people.")
        case SharingError.notOwner: return tr("Only the group owner can invite people.")
        case SharingError.alreadyInGroup: return tr("You are already in this group.")
        case BackendError.notSignedIn: return tr("Sign in to iCloud in Settings to use groups. Your own habits still work.")
        default: return tr("Something went wrong with iCloud. Try again later.")
        }
    }

    /// A tapped invitation: a shared-streak hub opens the join sheet. If the link cannot be read (offline), nothing is
    /// accepted (review M4b #12). An old people-group link is refused: groups are now shared streaks.
    @MainActor
    func acceptInvite(url: URL) async {
        guard let backend else { sharingError = Self.message(for: BackendError.notSignedIn); return }
        let zone: ZoneRef
        do { zone = try await backend.peekShare(url) } catch { sharingError = Self.message(for: error); return }
        guard SharedZones.isHub(zone.name) else { sharingError = Self.message(for: SharingError.notAGroupInvite); return }
        await acceptSharedInvite(url: url)
    }

    /// Leaves every shared streak (an owner with others hands over) and deletes whatever is left in my own iCloud
    /// database for this app. My habits and their history stay.
    @MainActor
    func deleteAllSharedData() async {
        if let ps = publicSync { await withSharingGate { try? await ps.deleteAllMyData() } }
        guard let shared = sharedSharing, let backend else { return }
        await withSharingGate {
            for s in data.sharedStreaks where s.cloud != nil { try? await shared.leave(s.id) }
            for z in (try? await backend.ownedZones()) ?? [] { try? await backend.deleteZone(z) }
        }
    }

    /// Everything the Groups tab needs to know before it offers sharing.
    var canShare: Bool { (backend != nil || publicStore != nil) && cloudStatus == .available }
}
