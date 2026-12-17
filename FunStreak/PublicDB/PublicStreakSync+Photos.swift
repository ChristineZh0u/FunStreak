import CryptoKit
import Foundation

/// P9: photo proof on check-in (docs/PUBLIC_DB_PLAN.md 14.0). One record per photo, named from the key, user and day,
/// listed in the writer's member record and fetched BY NAME (no query). Both parts are sealed: `box` holds the day and
/// a 160 px thumb, `photoData` the photo.
extension PublicStreakSync {
    /// How long a photo stays on the server and on phones. nil = forever (product decision: photos do not expire).
    /// To bring expiry back, set a number of seconds here: writers delete after it, readers ignore after it, old keys go after it.
    static let photoRetention: TimeInterval? = nil
    /// Is a photo (or an old key) from `t` still kept?
    static func photoAlive(since t: Date, now: Date) -> Bool { photoRetention.map { now.timeIntervalSince(t) < $0 } ?? true }
    /// What a phone loads: each person's newest photos within this many days. Older ones stay on the server.
    /// shortcut: no way to browse older photos yet; add a Memories screen that fetches by name when wanted.
    static let photoReadDays = 60, photoReadMax = 62
    /// How many photo names a member record lists (newest first). About 13 months at one a day.
    static let photoListMax = 400
    /// The member record lists only photos of the last 62 days (readers load 60). Older ones stay on the server and in my local
    /// list, and their names are derived from the key, so a later Memories screen can fetch them by name.
    static let photoListDays = 62
    static let photoKind = "photo", photoDataKind = "photoData"

    func photoContext(_ k: StreakKey, name: String, full: Bool) -> BoxContext {
        BoxContext(tag: k.photoTag, recordName: name, kind: full ? Self.photoDataKind : Self.photoKind, generation: k.generation)
    }

    // MARK: Writer

    /// Adds today's photo for this streak, or replaces it (same record). The check-in never waits for it: a failed
    /// upload stays pending (sealed) and is sent again on the next sync.
    func addPhoto(_ id: UUID, image: Data) async throws {
        let today = self.today
        let note = streak(id)?.pub?.myPhotos.first { $0.day == today }?.caption
        try await post(id, image: image, caption: note)                 // a new photo keeps today's note
    }

    /// A short note (at most 140 characters, one line) with the same rules as a comment. Nil when empty.
    static func cleanCaption(_ raw: String?) -> String? {
        raw.flatMap { cleanText($0, maxChars: captionMaxChars, maxBytes: captionMaxBytes) }
    }
    static let captionMaxChars = 140, captionMaxBytes = 420

    /// Posts of today and yesterday can be edited. Readers accept a post record saved at most 2 days from its day and show the
    /// first post time only within 3 days of the save, so older edits would vanish or move for friends; those can be deleted.
    static func isEditable(_ day: LocalDay, today: LocalDay) -> Bool { day >= today.adding(-1) && day <= today.adding(1) }

    /// Today's post for this streak (docs/FEED_COMMENTS_PLAN.md, check-in notes): a photo, a note, or both, in ONE record
    /// (the photo record; its sealed `box` carries the note), so no new record type or field. `image` nil keeps today's photo;
    /// `caption` is the note as it should be afterwards (nil or empty clears it). Nothing at all removes the post.
    ///
    /// `day`: an earlier post of mine to edit (Edit caption / Change photo); it must exist, and be recent enough that readers
    /// still accept the record's new time (`editableDays`). `dropPhoto`: remove the photo, keep the note.
    func post(_ id: UUID, image: Data?, caption: String?, day editDay: LocalDay? = nil, dropPhoto: Bool = false) async throws {
        guard let s = streak(id), let pub = s.pub, pub.joinState == .joined else { throw PublicSyncError.notMember }
        if let signedIn = try? await store.currentUser(), pub.myUserID != signedIn { throw PublicSyncError.otherAccount }
        let k = try streakKey(id, generation: pub.generation), ident = try identity(id)
        let day = editDay ?? today
        // shortcut: a post sealed under an older key (before a key change) cannot be edited, only deleted.
        let old = pub.myPhotos.first { $0.day == day && $0.gen == k.generation }
        if let editDay, editDay != today, old == nil || !Self.isEditable(editDay, today: today) { throw PublicSyncError.photoGone }
        let cap = Self.cleanCaption(caption)
        var photoBytes: Data?
        var thumbBytes = Data()
        if let image {
            let prepared = try PhotoPrep.prepare(image)
            photoBytes = prepared.photo; thumbBytes = prepared.thumb
        } else if !dropPhoto, let old, old.image != false {
            // Keep the photo: reopened from the sealed cache. If that fails, stop: never drop a photo by accident.
            guard let mine = visiblePhotos(id).last(where: { $0.name == old.name }), let t = thumb(id, mine) else { throw PublicSyncError.photoGone }
            photoBytes = try await fullPhoto(id, mine); thumbBytes = t
        }
        if photoBytes == nil && cap == nil {
            if old != nil { await removePhoto(id, day: day) }
            return
        }
        if image == nil, !dropPhoto, let old, old.caption == cap { return }    // nothing changed
        let name = old?.name ?? k.photoName(user: pub.myUserID, day: day)
        let payload = PhotoPayload(streakID: id.uuidString, signingKey: ident.signingPublic, day: day, thumb: thumbBytes, caption: cap)
        var pending = try seal(id, payload: payload, photo: photoBytes, key: k, name: name, rev: (old?.rev ?? 0) + 1)
        pending.ref.at = old?.at ?? now()                                   // an edit keeps the time the post was made
        pending.ref.edited = editDay != nil ? true : old?.edited
        try photos.addPending(pending)
        do { try await upload(pending) } catch { throw PublicSyncError.queued }       // it is on this phone; the next sync sends it
    }

    private func seal(_ id: UUID, payload: PhotoPayload, photo: Data?, key k: StreakKey, name: String, rev: Int?) throws -> PendingPhoto {
        let box = try SharedCodec.encodeStrict(PublicEnvelope(k: Self.photoKind,
                                                    body: try Box.seal(try SharedCodec.encodeStrict(payload), key: k.encKey,
                                                                       context: photoContext(k, name: name, full: false),
                                                                       maxPlain: Box.maxPhotoBoxPlain)))
        let full = try photo.map { try Box.seal($0, key: k.encKey, context: photoContext(k, name: name, full: true),
                                                bucket: Box.photoBucket, max: Box.maxPhotoSealed, maxPlain: Box.maxPhotoPlain) } ?? Data()
        return PendingPhoto(streakID: id,
                            ref: PhotoRef(day: payload.day, name: name, gen: k.generation, rev: rev, caption: payload.caption,
                                          image: photo == nil ? false : nil),
                            tag: k.photoTag, box: box, photoData: full)
    }

    /// Photo record first, then my member record that lists it (no listed-but-missing).
    func upload(_ p: PendingPhoto) async throws {
        do {
            if p.photoData.isEmpty { try await store.save(recordName: p.ref.name, tag: p.tag, box: p.box) }     // a note without a photo
            else { try await store.savePhoto(recordName: p.ref.name, tag: p.tag, box: p.box, photoData: p.photoData) }
        } catch BackendError.permissionDenied where !p.ref.name.hasSuffix("-1") {
            // Someone else took this name first (a squatter): open and seal again under `name-1`.
            let moved = try reseal(p, as: p.ref.name + "-1")
            photos.removePending(p.ref.name)
            try photos.addPending(moved)
            return try await upload(moved)
        }
        photos.cache(p.box, name: p.ref.name, full: false)
        if !p.photoData.isEmpty { photos.cache(p.photoData, name: p.ref.name, full: true) }
        photos.removePending(p.ref.name)
        var replaced: [String] = []
        edit(p.streakID) { st in
            replaced = st.pub?.myPhotos.filter { $0.day == p.ref.day && $0.name != p.ref.name }.map(\.name) ?? []
            st.pub?.myPhotos.removeAll { $0.day == p.ref.day }
            st.pub?.myPhotos.append(p.ref)
        }
        queueDeletes(replaced)
        try await publishMine(p.streakID)
        await flushDeletes()
    }

    private func reseal(_ p: PendingPhoto, as name: String) throws -> PendingPhoto {
        let k = try streakKey(p.streakID, generation: p.ref.gen)
        guard let outer: PublicEnvelope = SharedCodec.decode(p.box),
              let plain = try? Box.open(outer.body, key: k.encKey, context: photoContext(k, name: p.ref.name, full: false),
                                        maxPlain: Box.maxPhotoBoxPlain),
              let payload: PhotoPayload = SharedCodec.decode(plain) else { throw StreakCryptoError.badEnvelope }
        var photo: Data?
        if !p.photoData.isEmpty {
            photo = try? Box.open(p.photoData, key: k.encKey, context: photoContext(k, name: p.ref.name, full: true),
                                  bucket: Box.photoBucket, max: Box.maxPhotoSealed, maxPlain: Box.maxPhotoPlain)
            if photo == nil { throw StreakCryptoError.badEnvelope }
        }
        var moved = try seal(p.streakID, payload: payload, photo: photo, key: k, name: name, rev: p.ref.rev)
        moved.ref.at = p.ref.at
        moved.ref.edited = p.ref.edited
        return moved
    }

    /// On each sync: send what is still pending, expire my own photos when a retention is set, retry queued deletes.
    func syncMyPhotos(_ id: UUID) async {
        for p in photos.pending(id) { try? await upload(p) }
        if let life = Self.photoRetention {
            let cutoff = today.adding(-Int(life / 86_400))
            var expired: [String] = []
            edit(id) { st in
                expired = st.pub?.myPhotos.filter { $0.day < cutoff }.map(\.name) ?? []
                st.pub?.myPhotos.removeAll { $0.day < cutoff }
            }
            queueDeletes(expired)
            for name in expired { photos.uncache(name) }
        }
        await flushDeletes()
    }

    /// The check-in of `day` was taken back: its photo record goes too (queued, so an offline phone deletes it later),
    /// then the member record that listed it is sent again.
    func removePhoto(_ id: UUID, day: LocalDay) async {
        var names: [String] = []
        edit(id) { st in
            names = st.pub?.myPhotos.filter { $0.day == day }.map(\.name) ?? []
            st.pub?.myPhotos.removeAll { $0.day == day }
        }
        for p in photos.pending(id) where p.ref.day == day { photos.removePending(p.ref.name); names.append(p.ref.name) }
        guard !names.isEmpty else { return }
        queueDeletes(names)
        for name in names { photos.uncache(name) }
        edit(id) { $0.photos.removeAll { names.contains($0.name) } }
        try? await publishMine(id)
        await flushDeletes()
    }

    /// Names are derived now, so a record can be written again after its name was queued for deletion (leave, then join
    /// again). Every save of a name takes it out of the queue, so a late delete never removes a live record.
    func unqueueDelete(_ name: String) { local.update { $0.recordDeletes.removeAll { $0 == name } } }

    func queueDeletes(_ names: [String]) {
        guard !names.isEmpty else { return }
        local.update { d in for n in names where !d.recordDeletes.contains(n) { d.recordDeletes.append(n) } }
    }

    /// Deletes queued photo records (mine). A failure keeps the name for the next sync.
    func flushDeletes() async {
        for name in local.snapshot.recordDeletes {
            guard (try? await store.delete(recordName: name)) != nil else { continue }
            local.update { $0.recordDeletes.removeAll { $0 == name } }
        }
        // Keys of streaks whose last record deletes just worked, unless that streak was joined again meanwhile.
        let queue = Set(local.snapshot.recordDeletes)
        for (sid, names) in local.snapshot.keyCleanups where queue.isDisjoint(with: names) {
            guard let id = UUID(uuidString: sid) else { continue }
            let state = streak(id)?.pub?.joinState
            if state != .joined && state != .requested && state != .leaving { deleteKeys(id) }
            local.update { $0.keyCleanups[sid] = nil }
        }
    }

    // MARK: Reader

    /// Other members' listed photos: fetch by name what is not known yet, check everything, drop what expired.
    /// `listed`: user -> their listing, from their member record (already matched to the roster's signing key).
    func refreshPhotos(_ id: UUID, listed: [UserID: [PhotoRef]]) async {
        guard let s = streak(id), let pub = s.pub else { return }
        let hidden = Set(local.snapshot.hiddenPhotoCreators)
        let t = now(), from = today.adding(-Self.photoReadDays), to = today.adding(1)
        var keep: [SharedPhoto] = []
        var want: [String: (UserID, PhotoRef)] = [:]
        for (user, refs) in listed where !hidden.contains(user) {
            for ref in refs.sorted(by: { $0.day > $1.day }).prefix(Self.photoReadMax) where ref.day >= from && ref.day <= to
                && PhotoLimits.isValidName(ref.name) && (1...pub.generation).contains(ref.gen) {
                if var known = s.photos.first(where: { $0.name == ref.name && $0.userID == user }), known.rev == ref.rev {
                    known.createdAt = PhotoRef.shownTime(ref, recordTime: known.createdAt)       // never later than first read
                    if Self.photoAlive(since: known.createdAt, now: t) { keep.append(known) }
                } else {
                    want[ref.name] = (user, ref)
                }
            }
        }
        if !want.isEmpty, let boxes = try? await store.fetch(recordNames: Array(want.keys), withPhoto: false) {
            for b in boxes {
                guard let (user, ref) = want[b.recordName], b.creator == user,
                      let member = pub.roster.last(where: { $0.userID == user && $0.state == .approved }),
                      Self.photoAlive(since: b.modifiedAt, now: t),
                      let payload = openPhotoBox(id, box: b.box, name: b.recordName, gen: ref.gen),
                      payload.signingKey == member.signingKey, payload.day == ref.day,
                      abs(LocalDay(b.modifiedAt, in: TimeZone(identifier: member.timeZoneID) ?? timeZone).days(to: ref.day)) <= 2
                else { continue }
                photos.uncache(b.recordName)                       // an edited post: the old sealed copies go
                photos.cache(b.box, name: b.recordName, full: false)
                // An edited post keeps the time it was first shown here (the record's time is the edit's time).
                let firstShown = s.photos.first { $0.name == b.recordName && $0.userID == user }?.createdAt
                let recordTime = min(firstShown ?? b.modifiedAt, b.modifiedAt)
                keep.append(SharedPhoto(userID: user, day: ref.day, name: b.recordName, gen: ref.gen,
                                        createdAt: PhotoRef.shownTime(ref, recordTime: recordTime), rev: ref.rev,
                                        caption: Self.cleanCaption(payload.caption), hasImage: payload.thumb.isEmpty ? false : nil,
                                        edited: ref.edited))
            }
        }
        let gone = Set(s.photos.map(\.name)).subtracting(keep.map(\.name))
        for name in gone { photos.uncache(name) }
        let final = keep.sorted { ($0.day, $0.userID) < ($1.day, $1.userID) }
        edit(id) { $0.photos = final }
    }

    func openPhotoBox(_ id: UUID, box: Data, name: String, gen: Int) -> PhotoPayload? {
        guard let k = try? streakKey(id, generation: gen), let outer: PublicEnvelope = SharedCodec.decode(box), outer.k == Self.photoKind,
              let plain = try? Box.open(outer.body, key: k.encKey, context: photoContext(k, name: name, full: false),
                                        maxPlain: Box.maxPhotoBoxPlain),
              let p: PhotoPayload = SharedCodec.decode(plain), p.streakID == id.uuidString,
              PhotoLimits.isSafeThumb(p.thumb) else { return nil }
        return p
    }

    /// Mine and the others', newest day last, without hidden people.
    func visiblePhotos(_ id: UUID) -> [SharedPhoto] {
        guard let s = streak(id), let pub = s.pub else { return [] }
        let hidden = Set(local.snapshot.hiddenPhotoCreators)
        // My post's own time. It used to be `now()`, so my posts showed the time the app was opened (a new time every open).
        // A post from before build 143 has none: `.distantPast` means unknown, and the Feed uses when it was first seen.
        let mine = pub.myPhotos.map { SharedPhoto(userID: pub.myUserID, day: $0.day, name: $0.name, gen: $0.gen, createdAt: $0.at ?? .distantPast,
                                                  rev: $0.rev, caption: $0.caption, hasImage: $0.image, edited: $0.edited) }
        return (mine + s.photos).filter { !hidden.contains($0.userID) }
    }

    /// The 160 px thumb, opened in memory from the sealed cache.
    func thumb(_ id: UUID, _ photo: SharedPhoto) -> Data? {
        guard photo.showsImage, let cached = photos.cached(photo.name, full: false) else { return nil }
        guard let p = openPhotoBox(id, box: cached, name: photo.name, gen: photo.gen) else {
            // A corrupt or stale cache file: drop it, so the next sync fetches the box again (code review #17).
            photos.uncache(photo.name)
            edit(id) { $0.photos.removeAll { $0.name == photo.name } }
            return nil
        }
        return p.thumb
    }

    /// The full photo, opened in memory. Fetched once by name, then kept sealed in the cache.
    func fullPhoto(_ id: UUID, _ photo: SharedPhoto) async throws -> Data {
        let k = try streakKey(id, generation: photo.gen)
        func open(_ sealed: Data) -> Data? {
            try? Box.open(sealed, key: k.encKey, context: photoContext(k, name: photo.name, full: true),
                          bucket: Box.photoBucket, max: Box.maxPhotoSealed, maxPlain: Box.maxPhotoPlain)
        }
        if let cached = photos.cached(photo.name, full: true) {
            if let plain = open(cached) { return plain }
            photos.uncache(photo.name)                          // corrupt cache: fetch once more (code review #17)
            if let box = try? await store.fetch(recordNames: [photo.name], withPhoto: false).first?.box {
                photos.cache(box, name: photo.name, full: false)
            }
        }
        guard let b = try await store.fetch(recordNames: [photo.name], withPhoto: true).first, b.creator == photo.userID,
              let data = b.photoData, data.count <= Box.maxPhotoSealed, let plain = open(data) else { throw PublicSyncError.photoGone }
        photos.cache(data, name: photo.name, full: true)
        return plain
    }

    // MARK: Key chain (P6 change for photos, 14.0 #4)

    /// Owner: older keys still needed for photos (all of them while photos do not expire), each sealed under the current key.
    func keyChain(_ id: UUID, pub: PublicShare, key k: StreakKey) -> [String: Data]? {
        var chain: [String: Data] = [:]
        for g in stride(from: k.generation - 1, through: 1, by: -1) {
            guard let closed = pub.hubClosedAt[g], Self.photoAlive(since: closed, now: now()),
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

/// Bounds on what another member's photo records may contain (code review #2, #3).
enum PhotoLimits {
    static let maxThumbBytes = 24_000
    static let maxThumbPixels = 256
    static let maxPhotoPixels = 4096
    static let maxPhotoArea = 12_000_000

    /// `p-` + 32 hex (+ `-1` for a squatted name). Anything else is never used as a record or file name.
    static func isValidName(_ name: String) -> Bool {
        name.range(of: "^p-[0-9a-f]{32}(-1)?$", options: .regularExpression) != nil
    }

    static func isSafeThumb(_ data: Data) -> Bool {
        data.isEmpty || data.count <= maxThumbBytes && SafeImage.isSafe(data, maxSide: maxThumbPixels, maxArea: maxThumbPixels * maxThumbPixels)
    }
}
