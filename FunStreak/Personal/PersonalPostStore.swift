import Foundation

/// A photo and/or a few words for a check-in on a personal habit (one not in a shared streak). Local only: these live in
/// files on this iPhone, never in CloudKit, and are left out of backups so they never reach the person's iCloud either.
struct PersonalPost: Codable, Hashable, Identifiable {
    var habitID: UUID
    var day: LocalDay
    var caption: String?
    var hasImage: Bool
    var id: String { "\(habitID.uuidString)-\(day)" }
}

/// `PersonalPosts/<habit id>/<day>.json` (the note) and `<day>.jpg` (the photo: JPEG, about 150 KB, no EXIF). Plain files:
/// nothing here leaves the phone, so there is nothing to seal. File protection keeps them locked until first unlock.
final class PersonalPostStore {
    let root: URL
    private let fm = FileManager.default

    init(root: URL? = nil) {
        self.root = root ?? (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))?
            .appendingPathComponent("PersonalPosts", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("PersonalPosts", isDirectory: true)
    }

    private func dir(_ habit: UUID) -> URL { root.appendingPathComponent(habit.uuidString, isDirectory: true) }
    private func meta(_ habit: UUID, _ day: LocalDay) -> URL { dir(habit).appendingPathComponent("\(day).json") }
    private func photo(_ habit: UUID, _ day: LocalDay) -> URL { dir(habit).appendingPathComponent("\(day).jpg") }

    /// Saves today's post. `image` is JPEG already prepared by `PhotoPrep`. Nothing to keep deletes the post.
    func save(habit: UUID, day: LocalDay, image: Data?, caption: String?) throws {
        guard image != nil || caption != nil else { delete(habit: habit, day: day); return }
        try fm.createDirectory(at: dir(habit), withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true                                  // never in the person's iCloud backup
        var r = root
        try? r.setResourceValues(values)
        let opts: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        if let image { try image.write(to: photo(habit, day), options: opts) } else { try? fm.removeItem(at: photo(habit, day)) }
        let post = PersonalPost(habitID: habit, day: day, caption: caption, hasImage: image != nil)
        try JSONEncoder().encode(post).write(to: meta(habit, day), options: opts)
    }

    func post(habit: UUID, day: LocalDay) -> PersonalPost? {
        (try? Data(contentsOf: meta(habit, day))).flatMap { try? JSONDecoder().decode(PersonalPost.self, from: $0) }
    }

    func imageData(habit: UUID, day: LocalDay) -> Data? { try? Data(contentsOf: photo(habit, day)) }

    func all() -> [PersonalPost] {
        guard let habits = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [PersonalPost] = []
        for h in habits {
            for f in (try? fm.contentsOfDirectory(at: h, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
                if let p = (try? Data(contentsOf: f)).flatMap({ try? JSONDecoder().decode(PersonalPost.self, from: $0) }) { out.append(p) }
            }
        }
        return out
    }

    func delete(habit: UUID, day: LocalDay) {
        try? fm.removeItem(at: meta(habit, day))
        try? fm.removeItem(at: photo(habit, day))
    }

    /// The habit was deleted: all its posts go.
    func deleteAll(habit: UUID) { try? fm.removeItem(at: dir(habit)) }
}
