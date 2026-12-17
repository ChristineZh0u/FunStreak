import CryptoKit
import Photos
import UIKit

/// P9: the app side of photo proof (docs/PUBLIC_DB_PLAN.md 14.0). Shared streaks only; personal habits get none.
extension AppModel {
    static let supportEmail = "xinyinaonao@gmail.com"
    static let supportURL = URL(string: "https://christinezh0u.github.io/funstreak-support/")!

    /// Decrypted thumbnails live in memory only (14.0 #6).
    private static let thumbs = NSCache<NSString, UIImage>()

    var photosEnabled: Bool { publicSync != nil }

    /// Adds today's photo for this shared streak (or replaces it). The check-in already counted; a failed upload
    /// stays pending and goes out on the next sync.
    @MainActor
    @discardableResult
    func addPhoto(_ id: UUID, data: Data) async -> Bool {
        guard let ps = publicSync else { return false }
        do {
            try await ensurePublic(id)
            try await withSharingGate { try await ps.addPhoto(id, image: data) }
            sharingError = nil
            return true
        } catch PhotoPrep.PrepError.notAnImage {
            sharingError = SharingTexts.photoNotAnImage
        } catch PhotoPrep.PrepError.tooBig {
            sharingError = SharingTexts.photoNotAnImage
        } catch {
            if case PublicSyncError.notMember = error { sharingError = Self.message(for: error); return false }
            sharingError = SharingTexts.photoNotSentYet           // stays pending (sealed) and is retried
        }
        return false
    }

    /// Why photos and notes cannot be used on a streak right now (shown as a plain line, never silence).
    enum PostBlock: Equatable { case noICloud, oldStreak }

    /// A streak that was never invited to has no public side yet: the first post puts it there (owner alone is fine).
    func isLocalOnly(_ s: SharedStreak) -> Bool { s.pub == nil && s.cloud == nil && s.legacyFresh != true }

    func postBlock(_ s: SharedStreak) -> PostBlock? {
        if s.pub == nil && !isLocalOnly(s) { return .oldStreak }
        if s.pub != nil && s.pub?.joinState != .joined { return nil }
        if publicSync == nil || [.noAccount, .restricted, .unavailable].contains(cloudStatus) { return .noICloud }
        return nil
    }

    static func postBlockText(_ b: PostBlock) -> String {
        switch b {
        case .noICloud: tr("Photos and notes need iCloud. Sign in to iCloud in Settings.")
        case .oldStreak: tr("This streak was made with an older version. Make a new shared streak to use photos and notes.")
        }
    }

    /// `notSentYet`: saved on this phone and queued to send. `savedOnPhone`: kept as a personal post (the shared send could not start).
    /// `saveFailed`: nothing was saved.
    enum PostResult: Equatable { case posted, filtered, notAnImage, notSentYet, notMember, needsName, savedOnPhone, saveFailed }

    /// Puts a never-shared streak on the public side before its first post. Throws `nameRequired` without a valid name.
    @MainActor
    private func ensurePublic(_ id: UUID) async throws {
        guard let s = sharedStreak(id), s.pub == nil, isLocalOnly(s), let ps = publicSync else { return }
        try await withSharingGate { try await ps.share(id) }
    }

    /// Today's post for a shared streak: a photo, a short note (at most 140 characters) or both. `image` nil keeps today's photo;
    /// `caption` is the note as it should be afterwards. The word filter applies like it does to comments.
    @MainActor
    func post(_ id: UUID, image: Data?, caption: String?) async -> PostResult {
        let note = PublicStreakSync.cleanCaption(caption)
        if let note, CommentFilter.blocks(note) { return .filtered }
        guard let s = sharedStreak(id) else { return .notMember }
        // A never-shared streak whose share cannot start (no iCloud, or the share fails) keeps the post as a personal one:
        // the photo and the note are never lost. It is not queued for sharing later, so the text says "this iPhone only".
        guard let ps = publicSync else { return isLocalOnly(s) ? await saveAsPersonal(s, image: image, caption: note) : .notMember }
        do {
            if isLocalOnly(s) {
                do { try await ensurePublic(id) }
                catch PublicSyncError.nameRequired { return .needsName }
                catch { return await saveAsPersonal(s, image: image, caption: note) }
            }
            try await withSharingGate {
                try await ps.post(id, image: image, caption: note)
                await ps.publishNow(id)                              // readers find a post through my member record
            }
            sharingError = nil
            objectWillChange.send()
            return .posted
        } catch PublicSyncError.nameRequired { return .needsName
        } catch PhotoPrep.PrepError.notAnImage { return .notAnImage
        } catch PhotoPrep.PrepError.tooBig { return .notAnImage
        } catch PublicSyncError.notMember { return .notMember
        } catch PublicSyncError.queued {
            objectWillChange.send()
            return .notSentYet                                      // saved on this phone (sealed); the next sync sends it
        } catch {
            return .saveFailed                                      // it stopped before anything was kept
        }
    }

    @MainActor
    private func saveAsPersonal(_ s: SharedStreak, image: Data?, caption: String?) async -> PostResult {
        guard let habit = s.members.first(where: { $0.memberID == AppData.meID && $0.leftDay == nil })?.habitID else { return .saveFailed }
        let r = await postPersonal(habit: habit, image: image, caption: caption)
        return r == .posted ? .savedOnPhone : r
    }

    func visiblePhotos(_ s: SharedStreak) -> [SharedPhoto] { publicSync?.visiblePhotos(s.id) ?? [] }

    // MARK: My own post: edit, change photo, delete. The check-in and the streak never change here.

    /// The live copy of a post (after an edit the Feed item still holds the old one); nil once it is deleted.
    func livePhoto(_ streakID: UUID, name: String) -> SharedPhoto? {
        sharedStreak(streakID).flatMap { s in visiblePhotos(s).last { $0.name == name } }
    }

    /// Every group my post of `day` went to: the groups of the same habit that hold my post of that day. Edits and deletes go
    /// to all of them (one check-in, one post).
    func myPostGroups(_ streakID: UUID, day: LocalDay) -> [UUID] {
        guard let habit = sharedStreak(streakID)?.members.last(where: { $0.memberID == AppData.meID && $0.leftDay == nil })?.habitID
        else { return [streakID] }
        let ids = sharedStreaks(linkedTo: habit).filter { g in g.pub?.myPhotos.contains { $0.day == day } == true }.map(\.id)
        return ids.isEmpty ? [streakID] : ids
    }

    func canEditPost(_ day: LocalDay) -> Bool { PublicStreakSync.isEditable(day, today: todayKey) }

    /// Edit caption or Change photo on my post of `day`, in every group it went to. `image` nil keeps the photo; `dropPhoto`
    /// removes it. The post time stays; likes and comments stay (they belong to the check-in).
    @MainActor
    func editMyPost(_ streakID: UUID, day: LocalDay, caption: String?, image: Data? = nil, dropPhoto: Bool = false) async -> PostResult {
        let note = PublicStreakSync.cleanCaption(caption)
        if let note, CommentFilter.blocks(note) { return .filtered }
        guard let ps = publicSync else { return .notMember }
        var result = PostResult.posted
        for id in myPostGroups(streakID, day: day) {
            do {
                try await withSharingGate {
                    try await ps.post(id, image: image, caption: note, day: day, dropPhoto: dropPhoto)
                    await ps.publishNow(id)
                }
            } catch PublicSyncError.queued {
                if result == .posted { result = .notSentYet }          // saved on this phone; the next sync sends it
            } catch is PhotoPrep.PrepError {
                return .notAnImage
            } catch {
                if result == .posted { result = .saveFailed }
            }
        }
        objectWillChange.send()
        return result
    }

    /// Delete post: the photo and note go for everyone, in every group it went to. The check-in stays counted.
    @MainActor
    func deleteMyPost(_ streakID: UUID, day: LocalDay) async {
        guard let ps = publicSync else { return }
        for id in myPostGroups(streakID, day: day) { await ps.removePhoto(id, day: day) }
        objectWillChange.send()
    }

    /// Does today's check-in on this habit carry a photo or a note? (Taking it back would delete them.)
    func hasPostToday(_ habit: Habit.ID) -> Bool {
        if sharedStreaks(linkedTo: habit).contains(where: { todayPost($0, user: $0.pub?.myUserID) != nil }) { return true }
        return todayPersonal(habit) != nil
    }

    /// Today's post (photo, note or both) of one person in this streak, if any.
    func todayPost(_ s: SharedStreak, user: UserID?) -> SharedPhoto? {
        guard let user else { return nil }
        let today = todayKey
        return visiblePhotos(s).last { $0.userID == user && $0.day == today }
    }

    /// Today's photo of one person (a post that has one).
    func todayPhoto(_ s: SharedStreak, user: UserID?) -> SharedPhoto? {
        guard let p = todayPost(s, user: user), p.showsImage else { return nil }
        return p
    }

    func photoThumb(_ id: UUID, _ p: SharedPhoto) -> UIImage? {
        let key = "\(p.name)#\(p.rev ?? 0)" as NSString
        if let hit = Self.thumbs.object(forKey: key) { return hit }
        #if DEBUG
        if let demo = DemoSeed.photo(p) { Self.thumbs.setObject(demo, forKey: key); return demo }
        #endif
        guard let data = publicSync?.thumb(id, p),
              let cg = SafeImage.decode(data, maxSide: PhotoLimits.maxThumbPixels,
                                        maxArea: PhotoLimits.maxThumbPixels * PhotoLimits.maxThumbPixels, displayPixels: 256) else { return nil }
        let image = UIImage(cgImage: cg)
        Self.thumbs.setObject(image, forKey: key)
        return image
    }

    /// Full photos seen in the Feed, kept in memory only (never written anywhere in plain form). A few dozen at most.
    private static let fullImages: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 20; c.totalCostLimit = 60_000_000; return c
    }()
    private static func remember(_ image: UIImage, _ key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        fullImages.setObject(image, forKey: key as NSString, cost: cost)
    }

    func cachedFullPhoto(_ id: UUID, _ p: SharedPhoto) -> UIImage? { Self.fullImages.object(forKey: "\(p.name)#\(p.rev ?? 0)" as NSString) }

    @MainActor
    func fullPhoto(_ id: UUID, _ p: SharedPhoto) async -> UIImage? {
        let key = "\(p.name)#\(p.rev ?? 0)"
        if let hit = cachedFullPhoto(id, p) { return hit }
        #if DEBUG
        if let demo = DemoSeed.photo(p) { Self.remember(demo, key); return demo }
        #endif
        guard let ps = publicSync, let data = try? await ps.fullPhoto(id, p) else { return nil }
        // Decoded off the main thread, so scrolling the Feed stays smooth.
        let cg = await Task.detached(priority: .userInitiated) {
            SafeImage.decode(data, maxSide: PhotoLimits.maxPhotoPixels, maxArea: PhotoLimits.maxPhotoArea, displayPixels: 2048)
        }.value
        guard let cg else { return nil }
        let image = UIImage(cgImage: cg)
        Self.remember(image, key)
        return image
    }

    /// The photo as it was sealed (about 150 KB HEIC or JPEG, metadata already stripped), for Save to Photos.
    @MainActor
    func fullPhotoData(_ id: UUID, _ p: SharedPhoto) async -> Data? {
        guard let ps = publicSync else { return nil }
        return try? await ps.fullPhoto(id, p)
    }

    enum SaveToPhotosResult { case saved, denied, failed }

    /// Adds the photo to the Photos library with add-only permission (the app can never read the library).
    @MainActor
    func saveToPhotos(_ data: Data) async -> SaveToPhotosResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return .denied }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }
            return .saved
        } catch { return .failed }
    }

    /// "Hide photos from this person": by creator ID, in every streak, kept in the data file.
    func hidePhotos(from user: UserID, name: String = "") { setHidden(user, name: name, hidden: true) }

    func acceptPhotoRules() { commit { $0.photoRulesAccepted = true } }

    /// The report email. Facts the developer needs to find and delete the record in CloudKit Console; never a key,
    /// never the photo itself (that is a separate attachment the reporter chooses).
    static func reportBody(photo: SharedPhoto, tag: String, reason: String, version: String, note: String? = nil) -> String {
        let creator = SHA256.hash(data: Data(photo.userID.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return """
        Fun Streak photo report
        Reason: \(reason)
        Photo record: \(photo.name)
        Streak tag: \(tag)
        Creator (hash): \(creator)
        Day: \(photo.day)
        App: \(version)
        Note: \(note ?? "(not attached)")
        """
    }

    /// The report for a check-in note (the note lives in the photo record): the record name and photo tag, never a key.
    func captionReportBody(_ photo: SharedPhoto, reason: String, includeText: Bool, streak: SharedStreak?) -> String {
        Self.reportBody(photo: photo, tag: streak.map { photoTag($0, gen: photo.gen) } ?? "", reason: reason,
                        version: CloudErrorReport.appBuild, note: includeText ? photo.caption : nil)
    }

    func photoTag(_ s: SharedStreak, gen: Int) -> String {
        (try? publicSync?.streakKey(s.id, generation: gen))?.photoTag ?? ""
    }
}
