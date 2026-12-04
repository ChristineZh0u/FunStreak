import Foundation

/// The few bytes of iCloud key-value storage the hidden-people list needs. `NSUbiquitousKeyValueStore` in the app;
/// a dictionary in tests. Key-value storage has its own small quota (1 MB), apart from the person's iCloud storage.
protocol KeyValueSync: AnyObject {
    func array(forKey key: String) -> [Any]?
    func set(_ value: Any?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: KeyValueSync {}

final class InMemoryKeyValueSync: KeyValueSync {
    var values: [String: Any] = [:]
    func array(forKey key: String) -> [Any]? { values[key] as? [Any] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func synchronize() -> Bool { true }
}

/// P9 "Hide photos from this person", kept on every phone of the same iCloud account (survives a reinstall).
/// Union only: a hidden person stays hidden everywhere. Without iCloud the local list still works (the store simply
/// keeps its values on this phone).
final class HiddenPhotosSync {
    static let key = "hiddenPhotoCreators"
    static let cap = 500                     // shortcut: a list this long is far past any real group; trimmed oldest-first
    let store: KeyValueSync
    private var observer: NSObjectProtocol?

    init(store: KeyValueSync) { self.store = store }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    var remote: [String] { (store.array(forKey: Self.key) as? [String]) ?? [] }

    /// Local and remote together, written back to both. Returns the merged list.
    static func merge(_ local: [String], _ remote: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for u in local + remote where !u.isEmpty && seen.insert(u).inserted { out.append(u) }
        return Array(out.suffix(cap))
    }

    func push(_ merged: [String]) {
        guard merged != remote else { return }
        store.set(merged, forKey: Self.key)
        store.synchronize()
    }

    /// Calls `onChange` with the remote list whenever another phone changed it.
    func observe(_ onChange: @escaping ([String]) -> Void) {
        guard let kvs = store as? NSUbiquitousKeyValueStore else { return }
        observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                          object: kvs, queue: .main) { [weak self] _ in
            guard let self else { return }
            onChange(self.remote)
        }
        kvs.synchronize()
    }
}

extension AppModel {
    /// Merges the hidden list with the iCloud copy and keeps them in step from now on.
    func startHiddenPhotosSync(_ sync: HiddenPhotosSync) {
        hiddenPhotosSync = sync
        mergeHiddenPhotos(sync.remote)
        sync.observe { [weak self] remote in self?.mergeHiddenPhotos(remote) }
    }

    func mergeHiddenPhotos(_ remote: [String]) {
        let merged = HiddenPhotosSync.merge(data.hiddenPhotoCreators, remote)
        if merged != data.hiddenPhotoCreators { commit { $0.hiddenPhotoCreators = merged } }
        hiddenPhotosSync?.push(merged)
    }
}
