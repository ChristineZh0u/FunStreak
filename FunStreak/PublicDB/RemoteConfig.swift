import Foundation

/// An optional switch you can flip from the CloudKit Console without a new build. One public record named `config-v1` of the
/// existing type SSBox; its `tag` text carries the values, for example `v1|minBuild=130|sync=0|poll=30`. No new field, no index.
/// The app only reads it (at most once an hour) and never creates it. With no record, nothing changes.
struct RemoteConfig: Equatable {
    var minBuild: Int?
    var syncEnabled = true
    var pollSeconds: Int?

    static let recordName = "config-v1"
    /// The iCloud user ID that is allowed to write the record. Anyone with iCloud could create a record with this name first,
    /// so a record from any other creator is ignored. EMPTY means every config record is ignored (the switch is off until
    /// you put your own user record name here).
    static let trustedCreator = ""

    /// `v1|key=value|...`. Unknown keys are ignored; a text that does not start with `v1` is not a config.
    static func parse(_ tag: String) -> RemoteConfig? {
        let parts = tag.split(separator: "|", omittingEmptySubsequences: true).map(String.init)
        guard parts.first == "v1" else { return nil }
        var c = RemoteConfig()
        for part in parts.dropFirst() {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "minBuild": c.minBuild = Int(kv[1])
            case "sync": c.syncEnabled = kv[1] != "0"
            case "poll": c.pollSeconds = Int(kv[1])
            default: break
            }
        }
        return c
    }
}

extension PublicStreakSync {
    /// The config record: `.some(nil)` when it is not there (or not from the trusted creator), a value when it is, a throw when
    /// the read failed.
    func fetchConfig(trusted: String) async throws -> ConfigResult? {
        guard !trusted.isEmpty else { return nil }
        let boxes = try await store.fetch(recordNames: [RemoteConfig.recordName], withPhoto: false)
        guard let box = boxes.first(where: { $0.creator == trusted }) else { return ConfigResult(value: nil) }
        return ConfigResult(value: RemoteConfig.parse(box.tag))
    }
}

struct ConfigResult { var value: RemoteConfig? }
