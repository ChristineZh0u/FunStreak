import Foundation

/// Storage seam for this device's own data. Sync with other phones comes later behind its own protocol (plan M3).
protocol FunStreakRepository {
    func load() throws -> AppData
    func save(_ data: AppData) throws
}

struct JSONFileRepository: FunStreakRepository {
    var url: URL
    var now: () -> Date = Date.init
    var timeZone: TimeZone = .current

    static var `default`: JSONFileRepository {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return JSONFileRepository(url: dir.appendingPathComponent("funstreak.json"))
    }

    /// Where the pre-M1 file is kept before it is migrated. Written once, never overwritten.
    var backupURL: URL { url.deletingLastPathComponent().appendingPathComponent("funstreak.v1.backup.json") }

    func load() throws -> AppData {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppData() }
        let raw = try Data(contentsOf: url)
        if let current = try? JSONDecoder().decode(AppData.self, from: raw), current.version == 2 { return current }
        // An old or damaged file: keep a copy first, then use whatever can be read.
        if !FileManager.default.fileExists(atPath: backupURL.path) { try raw.write(to: backupURL, options: .atomic) }
        let migrated = Migration.isV2(raw) ? Migration.lenientV2(raw) : Migration.fromV1(raw, now: now(), timeZone: timeZone)
        try save(migrated)
        return migrated
    }

    func save(_ data: AppData) throws {
        try JSONEncoder().encode(data).write(to: url, options: .atomic)
    }
}

final class InMemoryRepository: FunStreakRepository {
    private var stored = AppData()
    func load() throws -> AppData { stored }
    func save(_ data: AppData) throws { stored = data }
}

/// Turns the pre-M1 file into the new model (plan §6). Bad entries are skipped, the rest is kept.
enum Migration {
    /// Decodes each element on its own, so one bad entry does not lose the whole list.
    private struct Lossy<T: Decodable>: Decodable {
        var items: [T]
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            var items: [T] = []
            while !c.isAtEnd {
                if let item = try? c.decode(T.self) { items.append(item) } else { _ = try? c.decode(Skip.self) }
            }
            self.items = items
        }
        private struct Skip: Decodable {}
    }

    private struct V1Group: Decodable {
        var id: UUID
        var name: String
        var habitID: UUID
        var members: [Member]
    }

    private struct V1CheckIn: Decodable {
        var habitID: UUID
        var memberID: UUID
        var day: Date
    }

    private struct V1File: Decodable {
        var habits: Lossy<Habit>?
        var groups: Lossy<V1Group>?
        var checkIns: Lossy<V1CheckIn>?
    }

    private struct Version: Decodable { var version: Int? }
    private struct V2File: Decodable {
        var habits: Lossy<Habit>?
        var groups: Lossy<FriendGroup>?
        var results: Lossy<DayResult>?
    }

    static func isV2(_ raw: Data) -> Bool { (try? JSONDecoder().decode(Version.self, from: raw))?.version == 2 }

    /// A damaged new-format file: keep every entry that still reads.
    static func lenientV2(_ raw: Data) -> AppData {
        guard let file = try? JSONDecoder().decode(V2File.self, from: raw) else { return AppData() }
        return AppData(habits: file.habits?.items ?? [], groups: file.groups?.items ?? [], results: file.results?.items ?? [])
    }

    static func fromV1(_ raw: Data, now: Date, timeZone: TimeZone) -> AppData {
        guard let old = try? JSONDecoder().decode(V1File.self, from: raw) else { return AppData() }
        let habits = old.habits?.items ?? []
        let habitIDs = Set(habits.map(\.id))
        let checkIns = (old.checkIns?.items ?? []).filter { habitIDs.contains($0.habitID) }
        let tz = timeZone.identifier
        let today = LocalDay(now, in: timeZone)

        // Each check-in becomes a "done" result. Sleep pass/fail is settled later from the night store.
        var seen = Set<GroupStreakRules.Key>()
        var results: [DayResult] = []
        for c in checkIns {
            let day = LocalDay(c.day, in: timeZone)
            let key = GroupStreakRules.Key(memberID: c.memberID, habitID: c.habitID, day: day)
            guard seen.insert(key).inserted else { continue }
            results.append(DayResult(memberID: c.memberID, habitID: c.habitID, day: day, status: .done,
                                     updatedAt: now, timeZoneID: tz))
        }

        // Each old group becomes a demo group: the owner and the placeholder people, all linked to the old habit.
        let groups: [FriendGroup] = (old.groups?.items ?? []).filter { habitIDs.contains($0.habitID) }.map { g in
            let memberIDs = Set(g.members.map(\.id)).union([AppData.meID])
            let days = results.filter { $0.habitID == g.habitID && memberIDs.contains($0.memberID) }.map(\.day)
            // The group "existed" from the day before its first check-in, so its whole history counts.
            let created = (days.min() ?? today).adding(-1)
            let myDays = results.filter { $0.habitID == g.habitID && $0.memberID == AppData.meID }.map(\.day)
            var people = g.members
            if !people.contains(where: { $0.id == AppData.meID }) { people.insert(AppData.me, at: 0) }
            let isSleep = habits.first { $0.id == g.habitID }?.sleep != nil
            return FriendGroup(
                id: g.id, name: g.name, createdAt: now, createdDay: created, suggestedGoal: nil,
                members: people.map { p in
                    Membership(memberID: p.id, name: p.name, joinedAt: now, joinDay: created, state: .approved,
                               isDemo: p.id != AppData.meID, timeZoneID: tz,
                               heartbeatDays: p.id == AppData.meID ? Set(myDays).union([today]) : [])
                },
                links: people.map { GroupLink(memberID: $0.id, habitID: g.habitID, isSleep: isSleep, linkedDay: created) },
                isDemo: true)
        }
        return AppData(habits: habits, groups: groups, results: results)
    }
}
