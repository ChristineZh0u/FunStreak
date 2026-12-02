import Foundation
import UIKit

/// M6: the app side of group sharing. It owns a `GroupSharing`, keeps it in step with the screen, and turns its errors into
/// short messages. Real CloudKit is behind `SharingBackend`; tests give `AppModel` the in-memory fake.
extension AppModel {
    // MARK: LocalStore (GroupSharing reads and writes the data through these)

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
        guard let backend else { return }
        sharing = GroupSharing(backend: backend, store: self, now: { [weak self] in self?.currentTime ?? Date() },
                               timeZone: Calendar.current.timeZone, displayName: { [weak self] in self?.displayName ?? "Friend" })
        updatesTask = Task { [weak self] in
            for await update in backend.updates { await self?.handle(update) }
        }
    }

    @MainActor
    func onBecameActive() async {
        retryLoadIfNeeded()
        refresh()
        settleExpiredExceptions()
        await refreshCloudStatus()
        await syncGroups(force: true)
    }

    @MainActor
    func refreshCloudStatus() async {
        guard let backend else { cloudStatus = .unavailable; return }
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
        guard let sharing, data.groups.contains(where: { $0.remote != nil }) else { return }
        if sharingBusy { return }
        if !force, let last = lastSyncAt, currentTime.timeIntervalSince(last) < 2 { return }
        sharingBusy = true
        defer { sharingBusy = false; lastSyncAt = currentTime }
        do {
            let failures = try await sharing.reconcile()
            // A transient failure (network, rate limit) is not shown: it clears on its own (review point 24).
            let real = failures.values.first { ($0 as? BackendError)?.isTransient != true }
            sharingError = real.map(Self.message(for:))
        } catch let e as BackendError where e.isTransient || e == .notSignedIn {
            sharingError = nil
        } catch {
            sharingError = Self.message(for: error)
        }
        refresh()    // the local flame ledger can now grow with other people's results
    }

    /// After a local change, send it soon (not on every tap).
    func scheduleSharingSync() {
        guard sharing != nil, data.groups.contains(where: { $0.remote != nil }) else { return }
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
            guard !doomed.isEmpty else { return }
            let others = Set(doomed.flatMap { $0.members.map(\.memberID) }).subtracting([AppData.meID])
            let doomedIDs = Set(doomed.map(\.id))
            d.groups.removeAll { doomedIDs.contains($0.id) }
            let stillUsed = Set(d.groups.flatMap { $0.members.map(\.memberID) })
            d.results.removeAll { others.contains($0.memberID) && !stillUsed.contains($0.memberID) }
        }
    }

    // MARK: Actions for the screens

    static func message(for error: Error) -> String {
        switch error {
        case BackendError.offline, BackendError.rateLimited: return tr("You are offline. Try again when you are back online.")
        case BackendError.quota: return tr("Your iCloud storage is full. Free up space to keep sharing.")
        case BackendError.notInvited, BackendError.invalidShareURL, SharingError.noDoorInfo:
            return tr("This link does not work any more. Ask for a new one.")
        case SharingError.alreadyInGroup: return tr("You are already in this group.")
        case BackendError.notSignedIn: return tr("Sign in to iCloud in Settings to use groups. Your own habits still work.")
        default: return tr("Something went wrong with iCloud. Try again later.")
        }
    }

    @MainActor
    private func perform<T>(_ body: (GroupSharing) async throws -> T) async -> T? {
        guard let sharing else { return nil }
        sharingBusy = true
        defer { sharingBusy = false }
        do {
            let value = try await body(sharing)
            sharingError = nil
            return value
        } catch {
            sharingError = Self.message(for: error)
            return nil
        }
    }

    /// Turns a local group into a shared one. Pretend people are dropped.
    @MainActor
    @discardableResult
    func shareGroup(_ id: UUID) async -> Bool {
        let ok: Void? = await perform { try await $0.shareGroup(id) }
        return ok != nil
    }

    @MainActor
    func inviteLink(_ id: UUID) async -> URL? { await perform { try await $0.inviteLink(id) } }

    /// Joins with the text of a link (pasted, or delivered by iOS when a link is tapped).
    @MainActor
    @discardableResult
    func joinGroup(link: String) async -> UUID? {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.hasPrefix("http") == true else {
            sharingError = tr("This link does not work any more. Ask for a new one.")
            return nil
        }
        return await joinGroup(url: url)
    }

    @MainActor
    @discardableResult
    func joinGroup(url: URL) async -> UUID? {
        let id = await perform { try await $0.join(url) }
        if id != nil { await syncGroups(force: true) }
        return id
    }

    @MainActor
    func leaveGroup(_ id: UUID) async {
        _ = await perform { try await $0.leaveGroup(id) }
    }

    @MainActor
    func removeMember(group id: UUID, user: String) async {
        _ = await perform { try await $0.removeMember(id, user: user) }
    }

    @MainActor
    func endGroup(_ id: UUID) async {
        _ = await perform { try await $0.endGroup(id) }
    }

    @MainActor
    func forgetGroup(_ id: UUID) async {
        _ = await perform { await $0.forgetGroup(id) }
    }

    @MainActor
    func deleteAllSharedData() async {
        _ = await perform { try await $0.deleteAllSharedData() }
    }

    @MainActor
    func isRemovalPending(group id: UUID, user: String) async -> Bool {
        guard let sharing else { return false }
        return await sharing.removalPending(id, user: user)
    }

    /// Allow or decline a person who asked to join a shared group. Returns false for a local (pretend) group.
    func vote(group id: UUID, member: UUID, allow: Bool) -> Bool {
        guard let g = group(id), g.remote != nil, g.members.first(where: { $0.memberID == member })?.userID != nil else { return false }
        Task { @MainActor in await castVote(group: id, member: member, allow: allow) }
        return true
    }

    @MainActor
    func castVote(group id: UUID, member: UUID, allow: Bool) async {
        guard let user = group(id)?.members.first(where: { $0.memberID == member })?.userID else { return }
        _ = await perform { sharing in
            allow ? try await sharing.approve(id, user: user) : try await sharing.decline(id, user: user)
        }
        await syncGroups(force: true)
    }

    /// Everything the Groups tab needs to know before it offers sharing.
    var canShare: Bool { backend != nil && cloudStatus == .available }
}
