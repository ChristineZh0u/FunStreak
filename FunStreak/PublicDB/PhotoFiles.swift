import Foundation

/// P9 (docs/PUBLIC_DB_PLAN.md 14.0 #6): photo bytes on this phone are only ever SEALED.
/// - `pending/`: a photo waiting to upload (Application Support, file protection until first unlock, not in backups).
///   Deleted once the save worked or the streak is gone.
/// - `cache/`: sealed boxes and sealed full photos already fetched (Caches). Opened in memory when a view shows them.
struct PendingPhoto: Codable, Equatable {
    var streakID: UUID
    var ref: PhotoRef
    var tag: String
    var box: Data
    var photoData: Data
}

final class PhotoFiles {
    let pendingDir: URL
    let cacheDir: URL
    private let fm = FileManager.default

    init(root: URL? = nil) {
        if let root {
            pendingDir = root.appendingPathComponent("PendingPhotos", isDirectory: true)
            cacheDir = root.appendingPathComponent("PhotoCache", isDirectory: true)
        } else {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            pendingDir = support.appendingPathComponent("PendingPhotos", isDirectory: true)
            cacheDir = caches.appendingPathComponent("PhotoCache", isDirectory: true)
        }
    }

    private func ready(_ dir: URL, backup: Bool) {
        guard !fm.fileExists(atPath: dir.path) else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        if !backup {
            var d = dir
            var v = URLResourceValues()
            v.isExcludedFromBackup = true
            try? d.setResourceValues(v)
        }
    }

    // MARK: Pending (sealed, waiting to upload)

    func addPending(_ p: PendingPhoto) throws {
        guard PhotoLimits.isValidName(p.ref.name) else { throw StreakCryptoError.badEnvelope }
        ready(pendingDir, backup: false)
        try SharedCodec.encodeStrict(p).write(to: pendingDir.appendingPathComponent(p.ref.name + ".json"),
                                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func pending(_ streakID: UUID? = nil) -> [PendingPhoto] {
        let files = (try? fm.contentsOfDirectory(at: pendingDir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { (try? Data(contentsOf: $0)).flatMap { SharedCodec.decode($0) as PendingPhoto? } }
            .filter { streakID == nil || $0.streakID == streakID }
    }

    func removePending(_ name: String) {
        guard PhotoLimits.isValidName(name) else { return }
        try? fm.removeItem(at: pendingDir.appendingPathComponent(name + ".json")) }

    // MARK: Cache (sealed)

    func cached(_ name: String, full: Bool) -> Data? {
        guard PhotoLimits.isValidName(name) else { return nil }
        return try? Data(contentsOf: cacheDir.appendingPathComponent(name + (full ? ".full" : ".box")))
    }

    func cache(_ data: Data, name: String, full: Bool) {
        guard PhotoLimits.isValidName(name) else { return }      // never a path from someone else's record (code review #2)
        ready(cacheDir, backup: false)
        try? data.write(to: cacheDir.appendingPathComponent(name + (full ? ".full" : ".box")),
                        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func uncache(_ name: String) {
        guard PhotoLimits.isValidName(name) else { return }
        for ext in [".box", ".full"] { try? fm.removeItem(at: cacheDir.appendingPathComponent(name + ext)) }
    }

    /// Every file name in both folders (tests check nothing in them decodes as an image).
    func allFiles() -> [URL] {
        [pendingDir, cacheDir].flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
    }
}
