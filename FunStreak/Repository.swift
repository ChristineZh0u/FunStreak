import Foundation

/// Storage seam. v1 saves to a JSON file on the device.
/// A shared backend (e.g. CloudKit) can be added later by writing another conformer.
protocol FunStreakRepository {
    func load() throws -> AppData
    func save(_ data: AppData) throws
}

struct JSONFileRepository: FunStreakRepository {
    var url: URL

    static var `default`: JSONFileRepository {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return JSONFileRepository(url: dir.appendingPathComponent("funstreak.json"))
    }

    func load() throws -> AppData {
        guard FileManager.default.fileExists(atPath: url.path) else { return AppData() }
        return try JSONDecoder().decode(AppData.self, from: Data(contentsOf: url))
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
