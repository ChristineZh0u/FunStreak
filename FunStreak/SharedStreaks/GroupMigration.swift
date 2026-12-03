import Foundation

/// Where the people-groups migration stands (plan §6.1, §15 #14). Kept in the data file, so a half-done migration
/// resumes on the next launch and is never marked done before its cloud step succeeded. Each field decodes on its own,
/// so a later build can add fields (review M5a #12).
struct GroupMigrationState: Codable, Hashable {
    var version = 1
    /// The latest backup file, written and read back before anything is dropped. Older copies are kept too.
    var backupFile: String?
    var verified = false
    /// The groups in the latest backup. A group not in it gets a fresh copy first (review M5a #3).
    var backedUp: [UUID] = []
    /// The person said Yes once; the cloud groups still to leave (retried until each succeeds).
    var agreed = false
    var pendingCloud: [UUID] = []
    /// Groups I own that were handed over to their oldest member, and when: they wait for the new owner (review M5a #6).
    var handingOver: [String: Date] = [:]
    var done = false
    var doneAt: Date?

    init() {}

    private enum Keys: String, CodingKey {
        case version, backupFile, verified, backedUp, agreed, pendingCloud, handingOver, done, doneAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        backupFile = try? c.decodeIfPresent(String.self, forKey: .backupFile)
        verified = (try? c.decodeIfPresent(Bool.self, forKey: .verified)) ?? false
        backedUp = (try? c.decodeIfPresent([UUID].self, forKey: .backedUp)) ?? []
        agreed = (try? c.decodeIfPresent(Bool.self, forKey: .agreed)) ?? false
        pendingCloud = (try? c.decodeIfPresent([UUID].self, forKey: .pendingCloud)) ?? []
        handingOver = (try? c.decodeIfPresent([String: Date].self, forKey: .handingOver)) ?? [:]
        done = (try? c.decodeIfPresent(Bool.self, forKey: .done)) ?? false
        doneAt = try? c.decodeIfPresent(Date.self, forKey: .doneAt)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(backupFile, forKey: .backupFile)
        try c.encode(verified, forKey: .verified)
        try c.encode(backedUp, forKey: .backedUp)
        try c.encode(agreed, forKey: .agreed)
        try c.encode(pendingCloud, forKey: .pendingCloud)
        try c.encode(handingOver, forKey: .handingOver)
        try c.encode(done, forKey: .done)
        try c.encodeIfPresent(doneAt, forKey: .doneAt)
    }
}

/// Everything the old groups held for their history: groups, links, ledgers, members, and other people's results.
/// iCloud ids and share links are left out (review M5a #13): they are not history, and a share link lets someone in.
struct GroupsBackup: Codable, Equatable {
    var version = 1
    var createdAt: Date
    var groups: [FriendGroup]
    var otherResults: [DayResult]
}

/// Moving from people-groups to shared streaks. Pure planning plus the backup file; the app runs the cloud step.
enum GroupMigration {
    /// Old backups are deleted this long after the migration is done (review M5a #5).
    static let keepAfterDone: TimeInterval = 90 * 86_400
    static let filePrefix = "groups-backup-"

    /// Local (pretend) groups are dropped once the backup is verified; real cloud groups wait for the person's Yes.
    static func plan(_ groups: [FriendGroup]) -> (local: [UUID], cloud: [UUID]) {
        (groups.filter { $0.remote == nil }.map(\.id), groups.filter { $0.remote != nil }.map(\.id))
    }

    static func contents(of data: AppData, now: Date) -> GroupsBackup {
        let others = Set(data.groups.flatMap { $0.members.map(\.memberID) }).subtracting([AppData.meID])
        let groups = data.groups.map { g -> FriendGroup in
            var g = g
            g.remote = nil
            g.members = g.members.map { var m = $0; m.userID = nil; return m }
            return g
        }
        return GroupsBackup(createdAt: now, groups: groups, otherResults: data.results.filter { others.contains($0.memberID) })
    }

    /// Writes the backup into `directory` (protected, not in the device backup), reads it back and checks it is the
    /// same, field for field. Returns the file only then.
    static func writeBackup(_ data: AppData, to directory: URL, now: Date) throws -> URL {
        let backup = contents(of: data, now: now)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let suffix = UUID().uuidString.prefix(8).lowercased()      // two runs in one second do not collide (#14)
        var url = directory.appendingPathComponent("\(filePrefix)\(stamp)-\(suffix).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(backup).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true                          // it holds other people's names and results (#13)
        try url.setResourceValues(values)
        try verify(url, expected: backup)
        return url
    }

    /// The file decodes to exactly `expected` (review M5a #4).
    static func verify(_ url: URL, expected: GroupsBackup) throws {
        let readBack = try JSONDecoder().decode(GroupsBackup.self, from: Data(contentsOf: url))
        guard readBack == expected else { throw CocoaError(.fileReadCorruptFile) }
    }

    /// Deletes every backup in `directory` (only called 90 days after the migration is done).
    static func deleteBackups(in directory: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.lastPathComponent.hasPrefix(filePrefix) { try? FileManager.default.removeItem(at: f) }
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups")
    }
}

extension AppModel {
    static var migrationSaveFailed: String {
        tr("Fun Streak could not save on this iPhone, so nothing was changed. Free up some space and try again.")
    }

    /// Runs on every foreground (cheap when nothing is left): back up and verify, then drop pretend groups. Real groups
    /// wait for the one Yes/No question. 90 days after it is done, the old copies are deleted.
    func prepareGroupsMigration(directory: URL = GroupMigration.defaultDirectory) {
        var state = data.groupsMigration ?? GroupMigrationState()
        if state.done {
            if data.groups.isEmpty { cleanUpGroupsBackups(state, directory: directory); return }
            state.done = false; state.doneAt = nil     // old groups came back (a restored file): go through them again
        }
        guard !data.groups.isEmpty || !state.pendingCloud.isEmpty else { return }
        // A group with no copy yet (the first run, or new since the last copy) gets a fresh, verified one first.
        if !data.groups.isEmpty, !Set(data.groups.map(\.id)).isSubset(of: state.backedUp) {
            guard let url = try? GroupMigration.writeBackup(data, to: directory, now: currentTime) else { return }  // retried next time
            state.backupFile = url.path
            state.verified = true
            state.backedUp = data.groups.map(\.id)
        }
        let (local, cloud) = GroupMigration.plan(data.groups)
        // Already agreed: a cloud group that showed up since then is left too (review M5a #11).
        if state.agreed { state.pendingCloud += cloud.filter { !state.pendingCloud.contains($0) } }
        let localPeople = Set(data.groups.filter { local.contains($0.id) }.flatMap { $0.members.map(\.memberID) })
        let now = currentTime
        do {
            try commitOrThrow { d in
                d.groups.removeAll { local.contains($0.id) }
                Self.dropResults(of: localPeople, in: &d)
                if cloud.isEmpty && state.pendingCloud.isEmpty { state.done = true; state.doneAt = now }
                d.groupsMigration = state
            }
        } catch {
            groupsMigrationError = Self.migrationSaveFailed
        }
    }

    private func cleanUpGroupsBackups(_ state: GroupMigrationState, directory: URL) {
        guard state.backupFile != nil, let doneAt = state.doneAt,
              currentTime.timeIntervalSince(doneAt) >= GroupMigration.keepAfterDone else { return }
        GroupMigration.deleteBackups(in: directory)
        try? commitOrThrow { $0.groupsMigration?.backupFile = nil }
    }

    /// Other people's results that only an old group used (my own results and shared-streak people's always stay).
    static func dropResults(of people: Set<UUID>, in d: inout AppData) {
        let stillUsed = Set(d.groups.flatMap { $0.members.map(\.memberID) } + d.sharedStreaks.flatMap { $0.members.map(\.memberID) })
        let gone = people.subtracting(stillUsed).subtracting([AppData.meID])
        d.results.removeAll { gone.contains($0.memberID) }
    }

    /// Real cloud groups remain and the person has not answered yet: ask once (Yes/No), with the backup to save.
    var needsGroupsMigrationAnswer: Bool {
        guard let s = data.groupsMigration, s.verified, !s.done, !s.agreed else { return false }
        return data.groups.contains { $0.remote != nil }
    }

    /// Yes was given but some old groups are not left yet (offline, or a hand-off still waiting).
    var groupsMigrationPending: Bool {
        guard let s = data.groupsMigration else { return false }
        return s.agreed && !s.done && !s.pendingCloud.isEmpty
    }

    var groupsMigrationDone: Bool { data.groupsMigration?.done == true }

    /// The latest copy, while the file is still there.
    var groupsBackupURL: URL? {
        guard let path = data.groupsMigration?.backupFile, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// The old cloud groups, for the question.
    var oldCloudGroupNames: [String] { data.groups.filter { $0.remote != nil }.map(\.name) }

    /// How many old groups I own with other people in them (these move to their oldest member).
    var ownedOldGroupsWithOthers: Int {
        data.groups.filter { $0.remote.map(LegacyGroupLeaver.othersCanTakeOver) ?? false }.count
    }

    /// The answer. Yes: take a fresh copy, then leave each old cloud group (an owner with others hands over). No: the
    /// groups stay as they are; the question comes back the next time the app starts.
    @MainActor
    func answerGroupsMigration(_ yes: Bool, directory: URL = GroupMigration.defaultDirectory) async {
        guard yes else { return }
        groupsMigrationError = nil
        let ids = data.groups.filter { $0.remote != nil }.map(\.id)
        do {
            // The groups kept syncing while the question was open: copy them as they are now (review M5a #3).
            let url = try GroupMigration.writeBackup(data, to: directory, now: currentTime)
            let backedUp = data.groups.map(\.id)
            // Saved to disk before any leave starts (review M5a #9).
            try commitOrThrow { d in
                var s = d.groupsMigration ?? GroupMigrationState()
                s.backupFile = url.path
                s.verified = true
                s.backedUp = backedUp
                s.agreed = true
                s.pendingCloud += ids.filter { !s.pendingCloud.contains($0) }
                d.groupsMigration = s
            }
        } catch {
            groupsMigrationError = Self.migrationSaveFailed
            return
        }
        await resumeGroupsMigration()
    }

    /// The resumable cloud step: each old group is left; a failure (offline, no iCloud) keeps it pending for later.
    /// It holds the sharing gate, so a sync never touches a group while it is being left, and runs once at a time.
    @MainActor
    func resumeGroupsMigration() async {
        guard !migrationRunning, let s = data.groupsMigration, s.agreed, !s.done else { return }
        migrationRunning = true
        defer { migrationRunning = false }
        await withSharingGate {
            var tried = Set<UUID>()
            while let id = data.groupsMigration?.pendingCloud.first(where: { !tried.contains($0) }) {
                tried.insert(id)
                guard await leaveOldGroup(id) else { continue }
            }
            if data.groupsMigration?.pendingCloud.isEmpty == true && data.groups.isEmpty {
                let now = currentTime
                do { try commitOrThrow { $0.groupsMigration?.done = true; $0.groupsMigration?.doneAt = now } }
                catch { groupsMigrationError = Self.migrationSaveFailed }
            }
        }
    }

    /// One old group. True when it is gone from iCloud and from this phone.
    @MainActor
    private func leaveOldGroup(_ id: UUID) async -> Bool {
        if let r = group(id)?.remote {
            // No iCloud here (a build or launch without it): keep it pending, never drop it unseen (review M5a #2).
            guard let backend else { return false }
            do {
                var since = data.groupsMigration?.handingOver[id.uuidString]
                if since == nil, try await LegacyGroupLeaver.leave(r, backend: backend) == .handingOver {
                    let now = currentTime
                    try commitOrThrow { $0.groupsMigration?.handingOver[id.uuidString] = now }
                    since = now
                }
                if let since {
                    guard try await LegacyGroupLeaver.finishHandOver(r, since: since, now: currentTime, backend: backend) else { return false }
                }
            } catch {
                return false      // offline, iCloud refused, or a save failed: try again next time
            }
        }
        let people = Set(group(id)?.members.map(\.memberID) ?? [])
        do {
            try commitOrThrow { d in
                d.groups.removeAll { $0.id == id }
                d.groupsMigration?.pendingCloud.removeAll { $0 == id }
                d.groupsMigration?.handingOver[id.uuidString] = nil
                Self.dropResults(of: people, in: &d)
            }
        } catch {
            groupsMigrationError = Self.migrationSaveFailed
            return false
        }
        return true
    }
}

import SwiftUI

/// The one question about old groups (one Yes/No, review M5a #17): what happens is spelled out above the buttons. After
/// Yes the sheet stays to show the result, with the copy to save again.
struct GroupsMigrationSheet: View {
    @EnvironmentObject private var model: AppModel
    @Binding var declined: Bool
    @Binding var showingResult: Bool
    @State private var working = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if showingResult && !working { result } else { question }
            }
            .padding(Theme.Space.xl)
        }
        .background(Theme.page.ignoresSafeArea())
        .presentationDetents([.large])
    }

    @ViewBuilder private var question: some View {
        SheetHeader(title: tr("Groups are now Shared Streaks"),
                    subtitle: tr("Your old groups were saved to a file. Leave them now? Your own habits and streaks stay."))
        let names = model.oldCloudGroupNames
        if !names.isEmpty {
            note(tr("Your old groups: \(names.joined(separator: ", "))"))
        }
        let owned = model.ownedOldGroupsWithOthers
        if owned > 0 {
            note(tr("You started \(owned) of these groups with other people. Each one moves to its oldest member, who keeps it going. A group is only deleted when you are the only one in it."))
        }
        note(tr("Use Fun Streak on another iPhone or iPad too? Update it there as well."))
        note(tr("The copy has other people's names and results. Keep it for yourself."))
        if let error = model.groupsMigrationError {
            Text(verbatim: error).font(Theme.Font.body).foregroundStyle(Theme.danger)
        }
        saveCopy
        if working { ProgressView().frame(maxWidth: .infinity) }
        Button(SharingTexts.yes, role: .destructive) {
            working = true
            showingResult = true
            Task {
                await model.answerGroupsMigration(true)
                working = false
                if model.data.groupsMigration?.agreed != true { showingResult = false }   // nothing changed: ask again
            }
        }
        .buttonStyle(.campfireDestructive)
        .disabled(working)
        .accessibilityIdentifier("migration-yes")
        Button(SharingTexts.no) { declined = true }
            .buttonStyle(.campfireSecondary)
            .disabled(working)
            .accessibilityIdentifier("migration-no")
    }

    @ViewBuilder private var result: some View {
        if model.groupsMigrationDone {
            SheetHeader(title: tr("Your old groups are gone"),
                        subtitle: tr("Your own habits and streaks stayed. The copy of your old groups is also in Settings."))
        } else {
            SheetHeader(title: tr("Leaving your old groups is not finished"),
                        subtitle: SharingTexts.migrationPendingNote)
            Button(tr("Try again")) { Task { await model.resumeGroupsMigration() } }
                .buttonStyle(.campfireSecondary)
                .accessibilityIdentifier("migration-retry")
        }
        saveCopy
        Button(tr("OK")) { showingResult = false }
            .buttonStyle(.campfirePrimary)
            .accessibilityIdentifier("migration-ok")
    }

    @ViewBuilder private var saveCopy: some View {
        if let url = model.groupsBackupURL {
            ShareLink(item: url) { Label(tr("Save the copy"), systemImage: "square.and.arrow.up") }
                .buttonStyle(.campfireSecondary)
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).font(Theme.Font.body).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .leading)
    }
}
