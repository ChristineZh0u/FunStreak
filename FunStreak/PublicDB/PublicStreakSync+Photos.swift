import CryptoKit
import Foundation

/// P9: photo proof on check-in (docs/PUBLIC_DB_PLAN.md 14.0). One record per photo, named from the key, user and day,
/// listed in the writer's member record and fetched BY NAME (no query). Both parts are sealed: `box` holds the day and
/// a 160 px thumb, `photoData` the photo. Expiry is the server time + 30 x 24 h on every phone.
extension PublicStreakSync {
    static let photoLife: TimeInterval = 30 * 86_400
    static let photoKind = "photo", photoDataKind = "photoData"

    func photoContext(_ k: StreakKey, name: String, full: Bool) -> BoxContext {
        BoxContext(tag: k.photoTag, recordName: name, kind: full ? Self.photoDataKind : Self.photoKind, generation: k.generation)
    }

    // MARK: Writer

    /// Adds today's photo for this streak, or replaces it (same record). The check-in never waits for it: a failed
    /// upload stays pending (sealed) and is sent again on the next sync.
    func addPhoto(_ id: UUID, image: Data) async throws {
        guard let s = streak(id), let pub = s.pub, pub.joinState == .joined else { throw PublicSyncError.notMember }
        let prepared = try PhotoPrep.prepare(image)
        let k = try streakKey(id, generation: pub.generation), ident = try identity(id)
        let day = today
        let name = pub.myPhotos.first { $0.day == day && $0.gen == k.generation }?.name ?? k.photoName(user: pub.myUserID, day: day)
        let payload = PhotoPayload(streakID: id.uuidString, signingKey: ident.signingPublic, day: day, thumb: prepared.thumb)
        let pending = try seal(id, payload: payload, photo: prepared.photo, key: k, name: name)
        try photos.addPending(pending)
        try await upload(pending)
    }

    private func seal(_ id: UUID, payload: PhotoPayload, photo: Data, key k: StreakKey, name: String) throws -> PendingPhoto {
        let box = SharedCodec.encode(PublicEnvelope(k: Self.photoKind,
                                                    body: try Box.seal(SharedCodec.encode(payload), key: k.encKey,
                                                                       context: photoContext(k, name: name, full: false))))
        let full = try Box.seal(photo, key: k.encKey, context: photoContext(k, name: name, full: true),
                                bucket: Box.photoBucket, max: Box.maxPhotoSealed)
        return PendingPhoto(streakID: id, ref: PhotoRef(day: payload.day, name: name, gen: k.generation), tag: k.photoTag,
                            box: box, photoData: full)
    }

    /// Photo record first, then my member record that lists it (no listed-but-missing).
    func upload(_ p: PendingPhoto) async throws {
        do {
            try await store.savePhoto(recordName: p.ref.name, tag: p.tag, box: p.box, photoData: p.photoData)
        } catch BackendError.permissionDenied where !p.ref.name.hasSuffix("-1") {
            // Someone else took this name first (a squatter): open and seal again under `name-1`.
            let moved = try reseal(p, as: p.ref.name + "-1")
            photos.removePending(p.ref.name)
            try photos.addPending(moved)
            return try await upload(moved)
        }
        photos.cache(p.box, name: p.ref.name, full: false)
        photos.cache(p.photoData, name: p.ref.name, full: true)
        photos.removePending(p.ref.name)
        var replaced: [String] = []
        edit(p.streakID) { st in
            replaced = st.pub?.myPhotos.filter { $0.day == p.ref.day && $0.name != p.ref.name }.map(\.name) ?? []
            st.pub?.myPhotos.removeAll { $0.day == p.ref.day }
            st.pub?.myPhotos.append(p.ref)
        }
        queuePhotoDeletes(replaced)
        try await publishMine(p.streakID)
        await flushPhotoDeletes()
    }

    private func reseal(_ p: PendingPhoto, as name: String) throws -> PendingPhoto {
        let k = try streakKey(p.streakID, generation: p.ref.gen)
        guard let outer: PublicEnvelope = SharedCodec.decode(p.box),
              let plain = try? Box.open(outer.body, key: k.encKey, context: photoContext(k, name: p.ref.name, full: false)),
              let payload: PhotoPayload = SharedCodec.decode(plain),
              let photo = try? Box.open(p.photoData, key: k.encKey, context: photoContext(k, name: p.ref.name, full: true),
                                        bucket: Box.photoBucket, max: Box.maxPhotoSealed) else { throw StreakCryptoError.badEnvelope }
        return try seal(p.streakID, payload: payload, photo: photo, key: k, name: name)
    }

    /// On each sync: send what is still pending, expire my own photos after 30 days, retry queued deletes.
    func syncMyPhotos(_ id: UUID) async {
        for p in photos.pending(id) { try? await upload(p) }
        let cutoff = today.adding(-30)
        var expired: [String] = []
        edit(id) { st in
            expired = st.pub?.myPhotos.filter { $0.day < cutoff }.map(\.name) ?? []
            st.pub?.myPhotos.removeAll { $0.day < cutoff }
        }
        queuePhotoDeletes(expired)
        for name in expired { photos.uncache(name) }
        await flushPhotoDeletes()
    }

    func queuePhotoDeletes(_ names: [String]) {
        guard !names.isEmpty else { return }
        local.update { d in for n in names where !d.photoDeletes.contains(n) { d.photoDeletes.append(n) } }
    }

    /// Deletes queued photo records (mine). A failure keeps the name for the next sync.
    func flushPhotoDeletes() async {
        for name in local.snapshot.photoDeletes {
            guard (try? await store.delete(recordName: name)) != nil else { continue }
            local.update { $0.photoDeletes.removeAll { $0 == name } }
        }
    }

    // MARK: Reader

    /// Other members' listed photos: fetch by name what is not known yet, check everything, drop what expired.
    /// `listed`: user -> their listing, from their member record (already matched to the roster's signing key).
    func refreshPhotos(_ id: UUID, listed: [UserID: [PhotoRef]]) async {
        guard let s = streak(id), let pub = s.pub else { return }
        let hidden = Set(local.snapshot.hiddenPhotoCreators)
        let t = now(), from = today.adding(-30), to = today.adding(1)
        var keep: [SharedPhoto] = []
        var want: [String: (UserID, PhotoRef)] = [:]
        for (user, refs) in listed where !hidden.contains(user) {
            for ref in refs.prefix(31) where ref.day >= from && ref.day <= to {
                if let known = s.photos.first(where: { $0.name == ref.name && $0.userID == user }) {
                    if t.timeIntervalSince(known.createdAt) < Self.photoLife { keep.append(known) }
                } else {
                    want[ref.name] = (user, ref)
                }
            }
        }
        if !want.isEmpty, let boxes = try? await store.fetch(recordNames: Array(want.keys), withPhoto: false) {
            for b in boxes {
                guard let (user, ref) = want[b.recordName], b.creator == user,
                      let member = pub.roster.last(where: { $0.userID == user && $0.state == .approved }),
                      t.timeIntervalSince(b.modifiedAt) < Self.photoLife,
                      let payload = openPhotoBox(id, box: b.box, name: b.recordName, gen: ref.gen),
                      payload.signingKey == member.signingKey, payload.day == ref.day,
                      abs(LocalDay(b.modifiedAt, in: TimeZone(identifier: member.timeZoneID) ?? timeZone).days(to: ref.day)) <= 2
                else { continue }
                photos.cache(b.box, name: b.recordName, full: false)
                keep.append(SharedPhoto(userID: user, day: ref.day, name: b.recordName, gen: ref.gen, createdAt: b.modifiedAt))
            }
        }
        let gone = Set(s.photos.map(\.name)).subtracting(keep.map(\.name))
        for name in gone { photos.uncache(name) }
        let final = keep.sorted { ($0.day, $0.userID) < ($1.day, $1.userID) }
        edit(id) { $0.photos = final }
    }

    func openPhotoBox(_ id: UUID, box: Data, name: String, gen: Int) -> PhotoPayload? {
        guard let k = try? streakKey(id, generation: gen), let outer: PublicEnvelope = SharedCodec.decode(box), outer.k == Self.photoKind,
              let plain = try? Box.open(outer.body, key: k.encKey, context: photoContext(k, name: name, full: false)),
              let p: PhotoPayload = SharedCodec.decode(plain), p.streakID == id.uuidString else { return nil }
        return p
    }

    /// Mine and the others', newest day last, without hidden people.
    func visiblePhotos(_ id: UUID) -> [SharedPhoto] {
        guard let s = streak(id), let pub = s.pub else { return [] }
        let hidden = Set(local.snapshot.hiddenPhotoCreators)
        let mine = pub.myPhotos.map { SharedPhoto(userID: pub.myUserID, day: $0.day, name: $0.name, gen: $0.gen, createdAt: now()) }
        return (mine + s.photos).filter { !hidden.contains($0.userID) }
    }

    /// The 160 px thumb, opened in memory from the sealed cache.
    func thumb(_ id: UUID, _ photo: SharedPhoto) -> Data? {
        photos.cached(photo.name, full: false).flatMap { openPhotoBox(id, box: $0, name: photo.name, gen: photo.gen) }?.thumb
    }

    /// The full photo, opened in memory. Fetched once by name, then kept sealed in the cache.
    func fullPhoto(_ id: UUID, _ photo: SharedPhoto) async throws -> Data {
        let k = try streakKey(id, generation: photo.gen)
        var sealed = photos.cached(photo.name, full: true)
        if sealed == nil {
            guard let b = try await store.fetch(recordNames: [photo.name], withPhoto: true).first, b.creator == photo.userID,
                  let data = b.photoData, data.count <= Box.maxPhotoSealed else { throw PublicSyncError.photoGone }
            photos.cache(data, name: photo.name, full: true)
            sealed = data
        }
        guard let sealed, let plain = try? Box.open(sealed, key: k.encKey, context: photoContext(k, name: photo.name, full: true),
                                                    bucket: Box.photoBucket, max: Box.maxPhotoSealed) else { throw PublicSyncError.photoGone }
        return plain
    }

    // MARK: Key chain (P6 change for photos, 14.0 #4)

    /// Owner: older keys still needed for photos (closed in the last 30 days), each sealed under the current key.
    func keyChain(_ id: UUID, pub: PublicShare, key k: StreakKey) -> [String: Data]? {
        var chain: [String: Data] = [:]
        for g in stride(from: k.generation - 1, through: 1, by: -1) {
            guard let closed = pub.hubClosedAt[g], now().timeIntervalSince(closed) < Self.photoLife,
                  let old = try? streakKey(id, generation: g),
                  let sealed = try? ChaChaPoly.seal(old.raw, using: k.encKey, authenticating: Self.chainAAD(g, to: k.generation)).combined
            else { continue }
            chain["\(g)"] = sealed
        }
        return chain.isEmpty ? nil : chain
    }

    static func chainAAD(_ g: Int, to current: Int) -> Data { Data("fs-chain-v1|g\(g)|to\(current)".utf8) }

    /// Member: store old keys from the hub's chain (a new phone or reinstall gets them back), and drop old keys the
    /// chain no longer lists.
    func absorbKeyChain(_ id: UUID, _ hub: HubPayload, key k: StreakKey) {
        var listed = Set<Int>()
        for (gs, sealed) in hub.keyChain ?? [:] {
            guard let g = Int(gs), g < k.generation, let box = try? ChaChaPoly.SealedBox(combined: sealed),
                  let raw = try? ChaChaPoly.open(box, using: k.encKey, authenticating: Self.chainAAD(g, to: k.generation)),
                  raw.count == 32 else { continue }
            listed.insert(g)
            if keys.get(KeyAccount.streakKey(id, generation: g)) == nil { try? keys.set(raw, for: KeyAccount.streakKey(id, generation: g)) }
        }
        for g in 1..<max(1, k.generation) where !listed.contains(g) { keys.delete(KeyAccount.streakKey(id, generation: g)) }
    }
}
