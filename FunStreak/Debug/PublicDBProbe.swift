#if DEBUG
import CloudKit
import SwiftUI

/// Plan B, P0 (docs/PUBLIC_DB_PLAN.md §2): a Debug-only probe of the CloudKit PUBLIC database. In Development it writes
/// one `SSBox`, finds it again by `tag`, saves and deletes a `CKQuerySubscription`, then deletes the record. Running it
/// once in Development also creates the `SSBox` type and its fields (`tag` String, `box` Bytes). The `tag` QUERYABLE
/// index must still be added in the Console before step 3 can pass. Public DB writes use the app's quota, not the
/// person's iCloud storage (UNVERIFIED U-P7), so a full iCloud is fine.
enum PublicDBProbe {
    static let recordType = "SSBox"

    /// The one record shape of Plan B: exactly two fields, `tag` (String) and `box` (Bytes, single value, never a list).
    static func makeRecord(tag: String, box: Data, name: String = "probe-\(UUID().uuidString.lowercased())") -> CKRecord {
        let r = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: name))   // default zone: public DB has no other
        r["tag"] = tag as NSString
        r["box"] = box as NSData
        return r
    }

    static func makeSubscription(tag: String) -> CKQuerySubscription {
        let s = CKQuerySubscription(recordType: recordType, predicate: NSPredicate(format: "tag == %@", tag),
                                    subscriptionID: "probe-\(tag)",
                                    options: [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion])
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true      // silent: a hint to fetch, nothing shown
        s.notificationInfo = info
        return s
    }

    struct Line: Equatable {
        var step: CloudStep
        var passed: Bool
        var detail: String
    }

    /// Runs every step even after a failure where that makes sense, so one run shows as much as possible. Covers the
    /// VERIFY checks of plan V2.8: query consistency, `__defaultOwner__`, the creator index, a 900 KB box and 6
    /// subscriptions. Foreign update/delete, signed-out reads and push on TestFlight are manual (DEVICE_TEST).
    static func run(_ db: ProbeDatabase, myUserID: () async throws -> String,
                    pause: (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                    tag: String = "probe" + String(UUID().uuidString.prefix(8)).lowercased(),
                    bigBoxBytes: Int = 900_000) async -> [Line] {
        var lines: [Line] = []
        func step(_ s: CloudStep, _ body: () async throws -> String) async -> Bool {
            do {
                let detail = try await cloudStep(s, body)
                lines.append(Line(step: s, passed: true, detail: detail))
                return true
            } catch {
                var detail = CloudErrorReport.oneLine(error)
                if let ck = CloudErrorReport.ckError(error) { detail += " · " + CloudErrorReport.scrub(ck.localizedDescription) }
                lines.append(Line(step: s, passed: false, detail: detail))
                return false
            }
        }
        var me: String?
        _ = await step(.account) {
            me = try await myUserID()
            return "iCloud user ID read (\(me?.prefix(1) == "_" ? "ok" : "unusual form"))"
        }
        let record = makeRecord(tag: tag, box: Data((0..<64).map { _ in UInt8.random(in: 0...255) }))
        var savedRecord: CKRecord?
        let saved = await step(.publicSave) {
            let r = try await db.save(record)
            savedRecord = r
            return "saved \(r.recordType), creator \(r.creatorUserRecordID == nil ? "none" : "set")"
        }
        if saved {
            // V2.8 / U-P11: the writer's own view of its creator ID.
            _ = await step(.publicDefaultOwner) {
                let creator = savedRecord?.creatorUserRecordID?.recordName ?? "nil"
                let kind = creator == me ? "my user ID" : (creator == CKCurrentUserDefaultName ? "__defaultOwner__" : "other")
                return "creator on my device = \(kind)"
            }
            // V2.8 / U-P10: how long until a query sees a fresh record (up to 10 tries, 1 s apart).
            _ = await step(.publicQuery) {
                for attempt in 1...10 {
                    let found = try await db.query(tag: tag, creator: nil)
                    if found.contains(record.recordID.recordName) { return "found by tag on try \(attempt) of 10" }
                    await pause(1)
                }
                throw ProbeError.notFound(0)
            }
            // V2.8 / U-P12: the creatorUserRecordID QUERYABLE index.
            _ = await step(.publicCreatorQuery) {
                guard let me else { throw ProbeError.noUser }
                let found = try await db.query(tag: tag, creator: CKRecord.ID(recordName: me))
                guard found.contains(record.recordID.recordName) else { throw ProbeError.notFound(found.count) }
                return "found by tag + creator"
            }
        }
        // V2.8: a 900 KB box saves (plan limit) and is deleted again.
        let big = makeRecord(tag: tag, box: Data(count: bigBoxBytes))
        if await step(.publicBigRecord, { _ = try await db.save(big); return "saved \(bigBoxBytes / 1000) KB box" }) {
            _ = await step(.publicDelete) { try await db.delete(big.recordID); return "big record deleted" }
        }
        let sub = makeSubscription(tag: tag)
        if await step(.publicSubscribe, { try await db.saveSubscription(sub); return "subscription saved" }) {
            _ = await step(.publicUnsubscribe) { try await db.deleteSubscription(sub.subscriptionID); return "subscription deleted" }
        }
        // V2.8 / U-P13: six subscriptions at once (one per streak for a person in 6 streaks).
        let six = (1...6).map { makeSubscription(tag: tag + "-\($0)") }
        var made: [CKSubscription.ID] = []
        _ = await step(.publicSubscriptionCap) {
            for s in six { try await db.saveSubscription(s); made.append(s.subscriptionID) }
            return "6 subscriptions saved"
        }
        for id in made { try? await db.deleteSubscription(id) }
        if saved {
            _ = await step(.publicDelete) { try await db.delete(record.recordID); return "record deleted" }
        }
        return lines
    }

    enum ProbeError: Error, CustomStringConvertible {
        case notFound(Int)
        case noUser
        var description: String {
            switch self {
            case .notFound(let n): "record not in query result (\(n) found)"
            case .noUser: "no iCloud user ID"
            }
        }
    }
}

/// The four public-DB calls the probe makes, so a test can run it without iCloud.
protocol ProbeDatabase {
    func save(_ record: CKRecord) async throws -> CKRecord
    /// `creator` adds `AND creatorUserRecordID == creator` (needs the `___createdBy` QUERYABLE index).
    func query(tag: String, creator: CKRecord.ID?) async throws -> [String]
    func saveSubscription(_ s: CKSubscription) async throws
    func deleteSubscription(_ id: CKSubscription.ID) async throws
    func delete(_ id: CKRecord.ID) async throws
}

extension CKDatabase: ProbeDatabase {
    // `save(_ record:) async throws -> CKRecord` is CloudKit's own method.

    func query(tag: String, creator: CKRecord.ID?) async throws -> [String] {
        let predicate = creator.map { NSPredicate(format: "tag == %@ AND creatorUserRecordID == %@", tag, CKRecord.Reference(recordID: $0, action: .none)) }
            ?? NSPredicate(format: "tag == %@", tag)
        let q = CKQuery(recordType: PublicDBProbe.recordType, predicate: predicate)
        let (results, _) = try await records(matching: q, desiredKeys: ["tag"], resultsLimit: 20)
        return results.compactMap { id, r in (try? r.get()) != nil ? id.recordName : nil }
    }

    func saveSubscription(_ s: CKSubscription) async throws { _ = try await save(s) }
    func deleteSubscription(_ id: CKSubscription.ID) async throws { _ = try await deleteSubscription(withID: id) }
    func delete(_ id: CKRecord.ID) async throws { _ = try await deleteRecord(withID: id) }
}

/// Settings > Developer > Public DB probe (P0). Debug builds only.
struct PublicDBProbeView: View {
    @State private var lines: [PublicDBProbe.Line] = []
    @State private var running = false

    var body: some View {
        Form {
            Section {
                Text(verbatim: "Writes, finds and deletes one SSBox in the PUBLIC database (Development in Debug builds). Needs iCloud sign-in. docs/PUBLIC_DB_PLAN.md §2.")
                    .font(.callout)
                Button {
                    running = true
                    Task {
                        let container = CKContainer(identifier: CloudKitBackend.containerID)
                        lines = await PublicDBProbe.run(container.publicCloudDatabase,
                                                        myUserID: { try await container.userRecordID().recordName })
                        running = false
                    }
                } label: { Text(verbatim: running ? "Running…" : "Run public DB probe") }
                .disabled(running)
                .accessibilityIdentifier("public-probe-run")
            }
            if !lines.isEmpty {
                Section {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        Text(verbatim: "\(l.passed ? "PASS" : "FAIL") \(l.step.rawValue): \(l.detail)").font(.caption).textSelection(.enabled)
                    }
                    ShareLink(item: lines.map { "\($0.passed ? "PASS" : "FAIL") \($0.step.rawValue): \($0.detail)" }.joined(separator: "\n")) {
                        Text(verbatim: "Send log")
                    }
                } header: { Text(verbatim: "Result") }
            }
        }
        .navigationTitle(Text(verbatim: "Public DB probe"))
    }
}
#endif
