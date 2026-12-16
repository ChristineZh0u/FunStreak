import Foundation

/// The few bytes of iCloud key-value storage the hidden-people list needs. `NSUbiquitousKeyValueStore` in the app;
/// a dictionary in tests. Key-value storage has its own small quota (1 MB), apart from the person's iCloud storage.
protocol KeyValueSync: AnyObject {
    func dictionary(forKey key: String) -> [String: Any]?
    func set(_ value: Any?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: KeyValueSync {}

final class InMemoryKeyValueSync: KeyValueSync {
    var values: [String: Any] = [:]
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func synchronize() -> Bool { true }
}

/// "Hide photos from this person", kept on every phone of the same iCloud account (survives a reinstall).
/// The newest change wins (hide and Unhide both count, code review #19). Without iCloud the local list still works.
struct HiddenPeople: Equatable {
    var users: [String: String]          // creator ID -> the name shown when they were hidden
    var at: Date

    static let key = "hiddenPeople"
    static let cap = 500                  // shortcut: far past any real group; the oldest go first

    var plist: [String: Any] { ["users": users, "at": at.timeIntervalSince1970] }

    init(users: [String: String], at: Date) { self.users = users.filter { !$0.key.isEmpty }; self.at = at }

    init?(plist: [String: Any]?) {
        guard let p = plist, let users = p["users"] as? [String: String], let at = p["at"] as? Double else { return nil }
        self.init(users: users, at: Date(timeIntervalSince1970: at))
    }
}

final class HiddenPhotosSync {
    let store: KeyValueSync
    private var observer: NSObjectProtocol?

    init(store: KeyValueSync) { self.store = store }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    var remote: HiddenPeople? { HiddenPeople(plist: store.dictionary(forKey: HiddenPeople.key)) }

    func push(_ value: HiddenPeople) {
        guard value != remote else { return }
        store.set(value.plist, forKey: HiddenPeople.key)
        store.synchronize()
    }

    /// Calls `onChange` with the remote value whenever another phone changed it.
    func observe(_ onChange: @escaping (HiddenPeople?) -> Void) {
        guard let kvs = store as? NSUbiquitousKeyValueStore else { return }
        observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                          object: kvs, queue: .main) { [weak self] _ in onChange(self?.remote) }
        kvs.synchronize()
    }
}

extension AppModel {
    var hiddenPeople: HiddenPeople {
        HiddenPeople(users: Dictionary(data.hiddenPhotoCreators.map { ($0, data.hiddenPhotoNames[$0] ?? "") }, uniquingKeysWith: { a, _ in a }),
                     at: data.hiddenUpdatedAt ?? .distantPast)
    }

    /// Takes whichever list changed last (this phone or iCloud), and keeps them in step from now on.
    func startHiddenPhotosSync(_ sync: HiddenPhotosSync) {
        hiddenPhotosSync = sync
        receiveHiddenPeople(sync.remote)
        sync.observe { [weak self] remote in self?.receiveHiddenPeople(remote) }
    }

    func receiveHiddenPeople(_ remote: HiddenPeople?) {
        let local = hiddenPeople
        guard let remote, remote.at > local.at else { if data.hiddenUpdatedAt != nil { hiddenPhotosSync?.push(local) }; return }
        setHiddenPeople(remote)
    }

    func setHiddenPeople(_ value: HiddenPeople) {
        let users = Array(value.users.keys.sorted().suffix(HiddenPeople.cap))
        commit { d in
            d.hiddenPhotoCreators = users
            d.hiddenPhotoNames = value.users.filter { users.contains($0.key) }
            d.hiddenUpdatedAt = value.at
        }
    }

    /// Hide or Unhide one person (the newest change wins on every phone).
    func setHidden(_ user: UserID, name: String, hidden: Bool) {
        var v = hiddenPeople
        if hidden { v.users[user] = Limits.clean(name, max: 40) } else { v.users[user] = nil }
        v.at = currentTime
        setHiddenPeople(v)
        hiddenPhotosSync?.push(hiddenPeople)
    }
}
