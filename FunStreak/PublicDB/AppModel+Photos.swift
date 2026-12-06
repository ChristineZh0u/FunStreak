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

    func visiblePhotos(_ s: SharedStreak) -> [SharedPhoto] { publicSync?.visiblePhotos(s.id) ?? [] }

    /// Today's photo of one person in this streak, if any.
    func todayPhoto(_ s: SharedStreak, user: UserID?) -> SharedPhoto? {
        guard let user else { return nil }
        let today = LocalDay(currentTime, in: Calendar.current.timeZone)
        return visiblePhotos(s).last { $0.userID == user && $0.day == today }
    }

    func photoThumb(_ id: UUID, _ p: SharedPhoto) -> UIImage? {
        let key = p.name as NSString
        if let hit = Self.thumbs.object(forKey: key) { return hit }
        guard let data = publicSync?.thumb(id, p),
              let cg = SafeImage.decode(data, maxSide: PhotoLimits.maxThumbPixels,
                                        maxArea: PhotoLimits.maxThumbPixels * PhotoLimits.maxThumbPixels, displayPixels: 256) else { return nil }
        let image = UIImage(cgImage: cg)
        Self.thumbs.setObject(image, forKey: key)
        return image
    }

    @MainActor
    func fullPhoto(_ id: UUID, _ p: SharedPhoto) async -> UIImage? {
        guard let ps = publicSync, let data = try? await ps.fullPhoto(id, p),
              let cg = SafeImage.decode(data, maxSide: PhotoLimits.maxPhotoPixels, maxArea: PhotoLimits.maxPhotoArea,
                                        displayPixels: 2048) else { return nil }
        return UIImage(cgImage: cg)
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
    static func reportBody(photo: SharedPhoto, tag: String, reason: String, version: String) -> String {
        let creator = SHA256.hash(data: Data(photo.userID.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return """
        Fun Streak photo report
        Reason: \(reason)
        Photo record: \(photo.name)
        Streak tag: \(tag)
        Creator (hash): \(creator)
        Day: \(photo.day)
        App: \(version)
        """
    }

    func photoTag(_ s: SharedStreak, gen: Int) -> String {
        (try? publicSync?.streakKey(s.id, generation: gen))?.photoTag ?? ""
    }
}
