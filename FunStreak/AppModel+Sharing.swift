import CloudKit
import Foundation
import UIKit

/// The app side of iCloud sharing. Shared streaks live on the public database (`PublicStreakSync`, Plan B); the
/// private-database `SharingBackend` is kept only to leave old people-groups and clean up old CKShare data (P7).
/// This turns errors into short messages.
extension AppModel {
    // MARK: LocalStore (the sharing code reads and writes the data through these)

    /// Read from the locked mirror, so a background sync never waits on the main thread to read.
    /// shortcut: `update` still hops to the main thread (it must not race the UI's own writes); make the store async when that shows in a trace.
    var snapshot: AppData { Thread.isMainThread ? data : dataMirror.get() }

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

    /// My own row: my real name with "(you)" once a name is set, else "Me".
    var selfLabel: String { nameReady ? tr("\(displayName) (you)") : tr("Me") }

    /// Is the saved name good enough to show to other people? (NameRule: 1 to 30 characters, not "Me".)
    var nameReady: Bool { NameRule.check(UserDefaults.standard.string(forKey: "displayName") ?? "") != nil }

    /// What goes out to other people: the saved name if it passes, else the last good name that was sent, else "Someone".
    /// Never "Me" (docs/NOTIFY_JOIN_PLAN.md 4). Sending paths that can ask (share, join) are blocked by `nameReady` first.
    var sendName: String {
        let d = UserDefaults.standard
        if let ok = NameRule.check(d.string(forKey: "displayName") ?? "") { d.set(ok, forKey: "lastSentName"); return ok }
        return d.string(forKey: "lastSentName") ?? tr("Someone")
    }

    /// Saves a typed name when it passes. False (and nothing saved) when it does not.
    @discardableResult
    func setDisplayName(_ raw: String) -> Bool {
        guard let ok = NameRule.check(raw) else { return false }
        UserDefaults.standard.set(ok, forKey: "displayName")
        objectWillChange.send()
        return true
    }

    func startSharing() {
        if let publicStore {
            publicSync = PublicStreakSync(store: publicStore, local: self, keys: keyStore, now: { [weak self] in self?.currentTime ?? Date() },
                                          timeZone: TimeZone.autoupdatingCurrent, displayName: { [weak self] in self?.sendName ?? "Someone" })
            publicSync?.feedMarks = { [weak self] habit in self?.feedMarks(habit: habit) }
            publicSync?.nameReady = { [weak self] in self?.nameReady ?? false }
            publicSync?.joinRequestArrived = { [weak self] _ in Task { @MainActor in self?.postJoinRequestNote() } }
            publicSync?.dayStartFrom = { [weak self] in self?.dayStartFromCache }
            // Only with the real public store (never in tests or -noCloud runs).
            if publicStore is CloudKitPublicStore { startHiddenPhotosSync(HiddenPhotosSync(store: NSUbiquitousKeyValueStore.default)) }
        }
        guard let backend else { return }
        updatesTask = Task { [weak self] in
            for await update in backend.updates { await self?.handle(update) }
        }
    }

    @MainActor
    func onBecameActive() async {
        retryLoadIfNeeded()
        notePausedScreenLimits()                 // access revoked: today of each limit habit is paused, never passed
        (screenTime as? DeviceActivityScreenTime)?.pruneOrphans(keep: Set(data.habits.filter(\.isPhoneJudged).map(\.id)))
        rearmScreenTimeIfNeeded()                // a check from an older build (no 80% warning) or missing: registered again
        refresh()
        prepareGroupsMigration()
        await resumeGroupsMigration()
        settleExpiredExceptions()
        await refreshCloudStatus()
        await cleanUpLegacySharing()
        await refreshRemoteConfig()
        // A full sync on every open is too many requests: once a minute at most (a push or a change syncs anyway).
        if lastSyncAt.map({ currentTime.timeIntervalSince($0) >= Self.foregroundSyncEvery }) ?? true { await syncGroups(force: true) }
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
    /// The work runs in a task the MODEL owns: a screen that goes away or a refresh that is restarted cannot cancel it (that
    /// showed as "Operation Cancelled" on every refresh). A call while one is running joins it; a forced call asks for one more
    /// round so a change made meanwhile is still sent.
    @MainActor
    func syncGroups(force: Bool = false, first: Set<UUID> = []) async {
        syncFirst.formUnion(first)
        if !force, let last = lastSyncAt, currentTime.timeIntervalSince(last) < 2 { return }
        if let run = syncRun {
            if force { syncAgain = true }
            await run.value
            return
        }
        let token = UUID()
        syncToken = token
        let run = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                syncAgain = false
                let firstIDs = syncFirst
                syncFirst = []
                if !sharingBusy { await syncPublicStreaks(first: firstIDs) }
                lastSyncAt = currentTime
                if let t = checkInSendingSince, sharingError == nil {
                    SyncTiming.noteCheckInSent(after: currentTime.timeIntervalSince(t))
                    checkInSendingSince = nil
                    lastCheckInSentAt = currentTime
                }
                if hasPublicStreaks { noteFeedItems(); await notifyAboutActivity() }
                refresh()    // finished shared periods are written to the ledger
            } while syncAgain
            if syncToken == token { syncRun = nil }                 // a run the watchdog already replaced must not clear the new one
        }
        syncRun = run
        // Watchdog: a CloudKit call that never returns must not block every later sync (about 90 s, then the next call starts fresh).
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.syncWatchdog))
            guard let self, syncToken == token, syncRun != nil else { return }
            run.cancel(); syncRun = nil; syncAgain = false
        }
        await run.value
    }

    // MARK: Light polling while a sharing screen is open

    /// While the Feed or a group page is on screen: often at first, slower while nothing new comes (Low Power: as before).
    static let pollDelays: [Double] = [10, 20, 30, 60, 120]
    static let lowPowerPollDelays: [Double] = [30, 120, 300]
    static let syncWatchdog: TimeInterval = 90
    /// Back in the app: a full sync unless one ran this recently.
    static let foregroundSyncEvery: TimeInterval = 15

    /// The Feed, the shared streak list and the streak screen call this when they show. One poller for all of them; it backs off
    /// while nothing happens (30 s, 2 min, 5 min) and starts again at 30 s after the person acts.
    /// A screen about shared streaks just opened: sync (every streak's friends) unless one ran in the last 20 seconds.
    @MainActor
    func syncOnOpen() async {
        guard hasPublicStreaks else { return }
        if let last = lastSyncAt, currentTime.timeIntervalSince(last) < 20 { return }
        await syncGroups(force: true)
    }

    @MainActor
    func watchStart() {
        watchers += 1
        if pollTask == nil { startPoll() }
    }

    @MainActor
    func watchStop() {
        watchers = max(0, watchers - 1)
        if watchers == 0 { pollTask?.cancel(); pollTask = nil; pollStep = 0 }
    }

    @MainActor
    func pollRestart() {
        pollStep = 0
        guard watchers > 0 else { return }
        pollTask?.cancel()
        startPoll()
    }

    @MainActor
    private func startPoll() {
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                var delays = ProcessInfo.processInfo.isLowPowerModeEnabled ? Self.lowPowerPollDelays : Self.pollDelays
                if let poll = remoteConfig?.pollSeconds, poll >= 10 { delays[0] = max(delays[0], Double(poll)) }
                try? await Task.sleep(for: .seconds(delays[min(pollStep, delays.count - 1)]))
                if Task.isCancelled { return }
                pollStep += 1
                let seenBefore = data.feedFirstSeen.count
                if hasPublicStreaks { await refreshFeed(poller: true) }
                if data.feedFirstSeen.count > seenBefore { pollStep = 0 }     // something new came: keep looking often
            }
        }
    }

    // MARK: Remote switch (optional)

    /// Reads the public record "config-v1" at most once an hour. No record, or one that is not from the trusted creator: nothing
    /// changes. Never created by the app.
    @MainActor
    func refreshRemoteConfig(trusted: String = RemoteConfig.trustedCreator, force: Bool = false) async {
        if !force, let at = configCheckedAt, currentTime.timeIntervalSince(at) < 3600 { return }
        guard let ps = publicSync else { return }
        configCheckedAt = currentTime
        guard let found = try? await ps.fetchConfig(trusted: trusted) else { return }     // a failed read keeps what we had
        remoteConfig = found.value
        serviceNotice = found.value.flatMap { Self.serviceNotice(for: $0, build: Self.buildNumber) }
    }

    static var buildNumber: Int { Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0 }

    static func serviceNotice(for c: RemoteConfig, build: Int) -> String? {
        if !c.syncEnabled { return tr("Sharing is paused for now. Your own habits keep working.") }
        if let min = c.minBuild, build < min { return tr("Please update Fun Streak to keep sharing.") }
        return nil
    }

    /// After a local change, send it soon (not on every tap).
    func scheduleSharingSync(first: Set<UUID> = []) {
        guard publicSync != nil && hasPublicStreaks else { return }
        Task { @MainActor [weak self] in self?.pollRestart() }          // the person acted: polling starts again, often
        syncFirst.formUnion(first)
        syncTask?.cancel()
        syncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(first.isEmpty ? 1.5 : 0.5))   // a check-in goes out almost at once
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
        case BackendError.rateLimited: return tr("Busy. Trying again in a moment.")
        case BackendError.offline: return tr("You are offline. Try again when you are back online.")
        case BackendError.quota: return SharingTexts.iCloudFull
        case BackendError.schemaNotReady: return SharingTexts.schemaNotReady
        case BackendError.notInvited:
            return tr("This invitation is for someone else. Ask the owner of the shared streak to invite you.")
        case BackendError.invalidShareURL, SharingError.noGroupInfo, SharingError.notAGroupInvite:
            return tr("This link does not work any more. Ask for a new one.")
        case BackendError.lookupFailed:
            return tr("This person isn't using iCloud with that email or phone. Try another one.")
        case PublicSyncError.inviteNotFound: return SharingTexts.inviteLinkGone
        case PublicSyncError.alreadyMember: return tr("You are already in this shared streak.")
        case PublicSyncError.full: return tr("A shared streak can have up to 20 people.")
        case PublicSyncError.declined: return tr("The owner did not let you in.")
        case PublicSyncError.noKeys: return SharingTexts.lostKey
        case PublicSyncError.notOwner: return tr("Only the owner can do this.")
        case PublicSyncError.notMember: return tr("Only people in this shared streak can add a photo.")
        case PublicSyncError.photoGone: return tr("The photo could not be opened. It may have been removed.")
        case PublicSyncError.deleteIncomplete: return tr("Some shared data could not be deleted yet. It is tried again when you are online.")
        case PublicSyncError.otherAccount: return SharingTexts.otherAccount
        case PublicSyncError.nameRequired: return tr("Type a name first. Other people see it.")
        case PublicSyncError.alreadyAsked: return tr("You already asked to join this shared streak. Wait for the owner's answer.")
        case PublicSyncError.successorOutdated: return tr("The person who would take over this group needs to update the app first. Ask them to update, then try again.")
        case SharingError.groupFull: return tr("A shared streak can have up to 20 people.")
        case SharingError.notOwner: return tr("Only the owner can do this.")
        case SharingError.alreadyInGroup: return tr("You are already in this shared streak.")
        case BackendError.notSignedIn: return tr("Sign in to iCloud in Settings to use shared streaks. Your own habits still work.")
        default: return tr("Something went wrong with iCloud. Try again later.")
        }
    }

    /// A tapped iCloud (CKShare) invitation is from an older build: nothing is accepted (P7). Shared streaks now use
    /// funstreak:// invite links.
    @MainActor
    func acceptInvite(url: URL) async {
        joinError = SharingTexts.oldInvite
    }

    /// Leaves every shared streak (an owner with others hands over) and deletes whatever is left in my own iCloud
    /// database for this app. My habits and their history stay.
    @MainActor
    func deleteAllSharedData() async {
        if let ps = publicSync {
            // Say so when something could not be deleted yet (it was silent before, review 1.17).
            do { try await withSharingGate { try await ps.deleteAllMyData() }; sharingError = nil } catch { sharingError = Self.message(for: error) }
        }
        guard let backend else { return }
        await withSharingGate {
            for z in (try? await backend.ownedZones()) ?? [] { try? await backend.deleteZone(z) }
        }
    }

    /// Everything the Groups tab needs to know before it offers sharing.
    var canShare: Bool { (backend != nil || publicStore != nil) && cloudStatus == .available }
}
