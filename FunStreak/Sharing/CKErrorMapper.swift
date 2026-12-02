import CloudKit
import Foundation

/// Turns a `CKError` into our own `BackendError` (review point 24). Kept separate from `CloudKitBackend` so it can be
/// unit-tested without an iCloud account. The `code -> BackendError` table is the only thing to get right; the mapper
/// takes a plain `CKError.Code` plus the zone it happened in, so a test needs no real `CKError`.
///
/// Apple page: https://developer.apple.com/documentation/cloudkit/ckerror/code
enum CKErrorMapper {
    /// Maps a CloudKit error code to our error. `zone` is the zone the call was about, when there is one.
    static func map(_ code: CKError.Code, zone: ZoneRef? = nil) -> BackendError {
        let z = zone ?? ZoneRef(name: "", owner: "")
        switch code {
        case .networkUnavailable, .networkFailure, .serviceUnavailable, .zoneBusy, .requestRateLimited:
            // All "try again later". Rate limit is kept apart so the app can back off harder.
            return code == .requestRateLimited ? .rateLimited : .offline
        case .notAuthenticated, .accountTemporarilyUnavailable:
            return .notSignedIn
        case .quotaExceeded:
            return .quota
        case .zoneNotFound, .userDeletedZone:
            return .zoneNotFound(z)
        case .permissionFailure:
            return .permissionDenied(z)
        case .unknownItem:
            return .zoneNotFound(z)
        case .serverRecordChanged:
            return .serverRecordChanged(z, "")
        case .alreadyShared:
            return .alreadyShared(z)
        case .participantMayNeedVerification:
            return .lookupFailed(z.owner)
        default:
            return .other("CKError \(code.rawValue)")
        }
    }

    /// Maps a thrown error, unwrapping a `CKError`. Anything else becomes `.other`.
    static func map(_ error: Error, zone: ZoneRef? = nil) -> BackendError {
        if let backend = error as? BackendError { return backend }
        if let ck = error as? CKError { return map(ck.code, zone: zone) }
        return .other(String(describing: type(of: error)))
    }
}
