import Foundation

/// Where the people-groups migration stands (plan §6.1, §15 #14). Kept in the data file, so a half-done migration
/// resumes on the next launch and is never marked done before its cloud step succeeded.
struct GroupMigrationState: Codable, Hashable {
    /// The backup file, written and read back before anything is dropped.
    var backupFile: String?
    var verified = false
    /// The person said Yes once; the cloud groups still to leave (retried until each succeeds).
    var agreed = false
    var pendingCloud: [UUID] = []
    var done = false
}

/// Everything the old groups held, so nothing is lost: groups, their links and ledgers, and other people's results.
struct GroupsBackup: Codable, Equatable {
    var version = 1
    var createdAt: Date
    var groups: [FriendGroup]
    var otherResults: [DayResult]
}

/// Moving from people-groups to shared streaks. Pure planning plus the backup file; the app runs the cloud step.
enum GroupMigration {
    /// Local (pretend) groups are dropped once the backup is verified; real cloud groups wait for the person's Yes.
    static func plan(_ groups: [FriendGroup]) -> (local: [UUID], cloud: [UUID]) {
        (groups.filter { $0.remote == nil }.map(\.id), groups.filter { $0.remote != nil }.map(\.id))
    }

    /// Writes the backup into `directory`, reads it back and decodes it. Returns the file only when it holds every group.
    static func writeBackup(_ data: AppData, to directory: URL, now: Date) throws -> URL {
        let others = Set(data.groups.flatMap { $0.members.map(\.memberID) }).subtracting([AppData.meID])
        let backup = GroupsBackup(createdAt: now, groups: data.groups, otherResults: data.results.filter { others.contains($0.memberID) })
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let url = directory.appendingPathComponent("groups-backup-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(backup).write(to: url, options: .atomic)
        let readBack = try JSONDecoder().decode(GroupsBackup.self, from: Data(contentsOf: url))
        guard readBack.groups.map(\.id) == data.groups.map(\.id), readBack.otherResults.count == backup.otherResults.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return url
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Backups")
    }
}

extension AppModel {
    /// Step 1, on launch: back up and verify, then drop pretend groups. Real groups wait for the one Yes/No question.
    func prepareGroupsMigration(directory: URL = GroupMigration.defaultDirectory) {
        guard !data.groups.isEmpty || data.groupsMigration?.pendingCloud.isEmpty == false else { return }
        var state = data.groupsMigration ?? GroupMigrationState()
        if state.done { return }
        if !state.verified, !data.groups.isEmpty {
            guard let url = try? GroupMigration.writeBackup(data, to: directory, now: currentTime) else { return }   // try again next launch
            state.backupFile = url.path
            state.verified = true
        }
        let (local, cloud) = GroupMigration.plan(data.groups)
        let localPeople = Set(data.groups.filter { local.contains($0.id) }.flatMap { $0.members.map(\.memberID) })
        commit { d in
            d.groupsMigration = state
            d.groups.removeAll { local.contains($0.id) }
            Self.dropResults(of: localPeople, in: &d)
            if cloud.isEmpty && state.pendingCloud.isEmpty { d.groupsMigration?.done = true }
        }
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

    var groupsBackupURL: URL? { data.groupsMigration?.backupFile.map(URL.init(fileURLWithPath:)) }

    /// The answer. Yes: leave each old cloud group (an owner's leave hands over as before). No: they stay untouched in
    /// iCloud and hidden here; the question comes back next launch.
    @MainActor
    func answerGroupsMigration(_ yes: Bool) async {
        guard yes else { return }
        let ids = data.groups.filter { $0.remote != nil }.map(\.id)
        commit { d in
            d.groupsMigration?.agreed = true
            let pending = Array(Set((d.groupsMigration?.pendingCloud ?? []) + ids))
            d.groupsMigration?.pendingCloud = pending
        }
        await resumeGroupsMigration()
    }

    /// The resumable cloud step: each old group is left; a failure (offline) keeps it pending for the next launch.
    @MainActor
    func resumeGroupsMigration() async {
        guard let s = data.groupsMigration, s.agreed, !s.done else { return }
        for id in s.pendingCloud {
            if let g = group(id), let r = g.remote, let backend, let sharing {
                do { try await backend.sync() } catch { continue }       // offline: try again next time
                await sharing.leaveCloud(r, deleteHub: r.role == .owner)  // an owner's leave hands over to the oldest member
            }
            let people = Set(group(id)?.members.map(\.memberID) ?? [])
            commit { d in
                d.groups.removeAll { $0.id == id }
                d.groupsMigration?.pendingCloud.removeAll { $0 == id }
                Self.dropResults(of: people, in: &d)
            }
        }
        if data.groupsMigration?.pendingCloud.isEmpty == true && data.groups.isEmpty {
            commit { $0.groupsMigration?.done = true }
        }
    }
}

import SwiftUI

/// The one question about old groups: a saved copy first, then Yes (leave them) or No (keep them hidden, ask again).
struct GroupsMigrationSheet: View {
    @EnvironmentObject private var model: AppModel
    @Binding var declined: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            SheetHeader(title: tr("Groups are now Shared Streaks"),
                        subtitle: tr("Your old groups were saved to a file. Leave them now? Your own habits and streaks stay."))
            if let url = model.groupsBackupURL {
                ShareLink(item: url) { Label(tr("Save the copy"), systemImage: "square.and.arrow.up") }
                    .buttonStyle(.campfireSecondary)
            }
            Button(SharingTexts.yes, role: .destructive) { Task { await model.answerGroupsMigration(true) } }
                .buttonStyle(.campfireDestructive)
                .accessibilityIdentifier("migration-yes")
            Button(SharingTexts.no) { declined = true }
                .buttonStyle(.campfireSecondary)
                .accessibilityIdentifier("migration-no")
        }
        .padding(Theme.Space.xl)
        .background(Theme.page.ignoresSafeArea())
        .presentationDetents([.medium])
        .interactiveDismissDisabled(false)
    }
}
