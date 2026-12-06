import CloudKit
import Foundation
import os

/// The steps of putting a shared streak into iCloud and opening Apple's sharing sheet. A failure names its step, so the
/// person (and we) can tell "create zone" from "save hub records" instead of "Something went wrong".
enum CloudStep: String {
    case account = "check iCloud account"
    case createZone = "create zone"
    case createShare = "save CKShare"
    case fetchShareURL = "fetch share URL"
    case saveHubRecords = "save hub records"
    case publish = "publish my records"
    case fetchShare = "fetch share"
    case presentSheet = "present sheet"
    case sharingSheet = "sharing sheet"
    // Plan B public database (docs/PUBLIC_DB_PLAN.md).
    case publicSave = "public save"
    case publicQuery = "public query by tag"
    case publicSubscribe = "public subscription save"
    case publicUnsubscribe = "public subscription delete"
    case publicDelete = "public delete"
    case publicDefaultOwner = "public creator ID on my device"
    case publicCreatorQuery = "public query by tag + creator"
    case publicBigRecord = "public 900 KB record"
    case publicSubscriptionCap = "public 6 subscriptions"
}

/// An error with the step it happened in and, when there was one, the CloudKit error behind it (unmapped).
struct StepFailure: Error {
    var step: CloudStep
    var error: Error
    var raw: Error? = nil
}

/// Keeps the last raw CloudKit error the mapper saw, so a step failure can report it after it was mapped.
/// shortcut: one slot for the whole app; a background sync error in the same moment could replace it. The invite path
/// holds the sharing gate, so app syncs do not run then. Upgrade to carrying the raw error inside BackendError.
enum CKErrorRecorder {
    private static let lock = NSLock()
    private static var stored: Error?     // guarded by `lock`
    static func record(_ e: Error) { lock.lock(); stored = e; lock.unlock() }
    static func reset() { lock.lock(); stored = nil; lock.unlock() }
    static var last: Error? { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Runs one step; a throw comes back as a `StepFailure` naming it, and is logged.
func cloudStep<T>(_ step: CloudStep, _ body: () async throws -> T) async throws -> T {
    if Task.isCancelled { throw CancellationError() }
    CKErrorRecorder.reset()
    do { return try await body() } catch let f as StepFailure { throw f } catch {
        let f = StepFailure(step: step, error: error, raw: CKErrorRecorder.last)
        DebugErrorLog.record(f)
        Logger(subsystem: "FunStreak", category: "sharing").error("\(CloudErrorReport.oneLine(f), privacy: .public)")
        throw f
    }
}

/// Plain-text facts about a CloudKit failure, for the alert and "Copy details". No names, emails or phone numbers:
/// zone names are cut to their kind (`ss-hub`, `ss-m`, `ss-inbox`) and record names to their first part.
enum CloudErrorReport {
    static let codeNames: [Int: String] = [
        1: "internalError", 2: "partialFailure", 3: "networkUnavailable", 4: "networkFailure", 5: "badContainer",
        6: "serviceUnavailable", 7: "requestRateLimited", 8: "missingEntitlement", 9: "notAuthenticated",
        10: "permissionFailure", 11: "unknownItem", 12: "invalidArguments", 13: "resultsTruncated",
        14: "serverRecordChanged", 15: "serverRejectedRequest", 16: "assetFileNotFound", 17: "assetFileModified",
        18: "incompatibleVersion", 19: "constraintViolation", 20: "operationCancelled", 21: "changeTokenExpired",
        22: "batchRequestFailed", 23: "zoneBusy", 24: "badDatabase", 25: "quotaExceeded", 26: "zoneNotFound",
        27: "limitExceeded", 28: "userDeletedZone", 29: "tooManyParticipants", 30: "alreadyShared",
        31: "referenceViolation", 32: "managedAccountRestricted", 33: "participantMayNeedVerification",
        34: "serverResponseLost", 35: "assetNotAvailable", 36: "accountTemporarilyUnavailable",
    ]

    static func codeText(_ code: Int) -> String { "\(code) \(codeNames[code] ?? "unknown")" }

    /// `ss-hub-<uuid>` -> `ss-hub`; the default zone and anything else keep a short safe form.
    static func zoneKind(_ name: String) -> String {
        for p in ["ss-hub", "ss-inbox", "ss-m", "hub", "m", "inbox"] where name.hasPrefix(p + "-") { return p }
        return name == CKRecordZone.default().zoneID.zoneName ? name : "zone"
    }

    static func recordKind(_ name: String) -> String {
        name == CKRecordNameZoneWideShare ? "share" : String(name.split(separator: "-").first ?? "")
    }

    /// The CloudKit error behind `error`, if any.
    static func ckError(_ error: Error) -> CKError? {
        if let f = error as? StepFailure { return (f.raw as? CKError) ?? ckError(f.error) }
        return error as? CKError
    }

    static func oneLine(_ error: Error) -> String {
        var parts: [String] = []
        if let f = error as? StepFailure { parts.append("step: \(f.step.rawValue)") }
        if let ck = ckError(error) {
            parts.append("CKError \(codeText(ck.errorCode))")
            if let inner = ck.partialErrorsByItemID?.values.compactMap({ $0 as? CKError }).first(where: { $0.code != .batchRequestFailed }) {
                parts.append("inside: \(codeText(inner.errorCode))")
            }
        } else {
            let inner = (error as? StepFailure)?.error ?? error
            parts.append("error: \(String(describing: inner))")
        }
        return parts.joined(separator: " · ")
    }

    /// The text "Copy details" puts on the clipboard.
    static func text(_ error: Error, build: String) -> String {
        var lines = ["Fun Streak sharing error", "build: \(build)"]
        if let f = error as? StepFailure { lines.append("step: \(f.step.rawValue)") }
        if let ck = ckError(error) {
            let ns = ck as NSError
            lines.append("error: \(ns.domain) \(codeText(ck.errorCode))")
            lines.append("description: \(scrub(ck.localizedDescription))")
            if let retry = ck.retryAfterSeconds { lines.append("retry after: \(Int(retry)) s") }
            if let server = ck.serverRecord {
                lines.append("server record: \(server.recordType) \(recordKind(server.recordID.recordName)), tag \(server.recordChangeTag == nil ? "none" : "yes")")
            }
            for (key, value) in (ck.partialErrorsByItemID ?? [:]).sorted(by: { "\($0.key)" < "\($1.key)" }) {
                let where_: String
                switch key {
                case let id as CKRecord.ID: where_ = "record \(recordKind(id.recordName)) in \(zoneKind(id.zoneID.zoneName))"
                case let id as CKRecordZone.ID: where_ = "zone \(zoneKind(id.zoneName))"
                default: where_ = "item"
                }
                let code = (value as? CKError).map { codeText($0.errorCode) } ?? String(describing: type(of: value))
                lines.append("partial: \(where_): \(code)")
            }
        } else {
            let inner = (error as? StepFailure)?.error ?? error
            lines.append("error: \(String(describing: inner))")
        }
        return lines.joined(separator: "\n")
    }

    /// CloudKit's own text can name zones and users (`zoneID=ss-hub-<uuid>:__defaultOwner__`, `_<32 hex>` user ids).
    /// Keep only the kind of zone, and drop the ids.
    static func scrub(_ text: String) -> String {
        var s = text
        let rules: [(String, String)] = [
            (#"zoneID=([A-Za-z0-9_.-]+)(:[A-Za-z0-9_]+)?"#, "zoneID=<zone>"),
            (#"\bss-(hub|inbox|m)-[A-Za-z0-9_-]+"#, "ss-$1"),
            (#"\b_[0-9a-f]{32}\b"#, "<user>"),
            (#"recordID=\S+"#, "recordID=<record>"),                     // public-DB record names (code review #16)
            (#"\bp-[0-9a-f]{32}(-1)?\b"#, "<photo>"),
            (#"\b[0-9a-f]{32}\b"#, "<tag>"),                             // join tags and streak tags
            (#"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b"#, "<name>"),
            (#"0x[0-9a-f]+"#, "0x…"),
        ]
        for (pattern, template) in rules {
            s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        // A zone name that survived inside zoneID= is put back as its kind.
        if let range = text.range(of: #"zoneID=([A-Za-z0-9_.-]+)"#, options: .regularExpression) {
            let name = String(text[range].dropFirst("zoneID=".count))
            s = s.replacingOccurrences(of: "zoneID=<zone>", with: "zoneID=\(zoneKind(name))")
        }
        return s
    }

    static var appBuild: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
}
