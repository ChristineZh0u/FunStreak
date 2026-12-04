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
        if let step = error as? StepFailure { return map(step.error, zone: zone) }
        if let ck = error as? CKError {
            CKErrorRecorder.record(ck)
            return map(ck, zone: zone)
        }
        return .other(String(describing: type(of: error)))
    }

    /// A partial failure is judged by what failed inside it: a full iCloud inside it is `.quota` (it was "Something went
    /// wrong" before), otherwise the first real inner error. `batchRequestFailed` only means "another item failed".
    static func map(_ ck: CKError, zone: ZoneRef?) -> BackendError {
        guard ck.code == .partialFailure else { return map(ck.code, zone: zone) }
        let inner = (ck.partialErrorsByItemID.map { Array($0.values) } ?? []).compactMap { $0 as? CKError }
        if inner.contains(where: { $0.code == .quotaExceeded }) { return .quota }
        if let first = inner.first(where: { $0.code != .batchRequestFailed }) { return map(first.code, zone: zone) }
        return map(ck.code, zone: zone)
    }
}
