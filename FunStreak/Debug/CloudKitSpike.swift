#if DEBUG || M0_SPIKE
import CloudKit
import SwiftUI
import UIKit

/// M0 spike: checks the CloudKit sharing assumptions in docs/SHARING_PLAN.md on two real iPhones.
/// Phone A owns the zones, phone B is the other member. Every step logs PASS, FAIL or INFO.
/// Development environment only (see FunStreak.entitlements). Developer-only text, not translated.
@MainActor
final class CloudKitSpike: ObservableObject {
    static let containerID = "iCloud.com.christinezhou.funstreak"

    let log: SpikeLog
    @Published var busy = false

    // Saved between steps and relaunches.
    @Published var myID = UserDefaults.standard.string(forKey: "m0.myID") ?? "" {
        didSet { UserDefaults.standard.set(myID, forKey: "m0.myID") }
    }
    @Published var otherID = UserDefaults.standard.string(forKey: "m0.otherID") ?? "" {
        didSet { UserDefaults.standard.set(otherID, forKey: "m0.otherID") }
    }
    @Published var memberShareURL = UserDefaults.standard.string(forKey: "m0.memberShareURL") ?? "" {
        didSet { UserDefaults.standard.set(memberShareURL, forKey: "m0.memberShareURL") }
    }
    @Published var hubShareURL = UserDefaults.standard.string(forKey: "m0.hubShareURL") ?? "" {
        didSet { UserDefaults.standard.set(hubShareURL, forKey: "m0.hubShareURL") }
    }
    /// Phone B's Apple ID email or phone number, for the private invite (step 5).
    @Published var inviteLookup = UserDefaults.standard.string(forKey: "m0.inviteLookup") ?? "" {
        didSet { UserDefaults.standard.set(inviteLookup, forKey: "m0.inviteLookup") }
    }
    @Published var pastedURL = UserDefaults.standard.string(forKey: "m0.pastedURL") ?? "" {
        didSet { UserDefaults.standard.set(pastedURL, forKey: "m0.pastedURL") }
    }

    private let memberZone = CKRecordZone.ID(zoneName: "spike-member", ownerName: CKCurrentUserDefaultName)
    private let hubZone = CKRecordZone.ID(zoneName: "spike-hub", ownerName: CKCurrentUserDefaultName)
    private let resultName = "spike-result"

    // Created on first use only: the container needs the iCloud entitlement, which unit tests do not exercise.
    private lazy var container = CKContainer(identifier: Self.containerID)

    init(log: SpikeLog = .shared) { self.log = log }

    private func run(_ check: String, _ body: @escaping () async throws -> Void) {
        busy = true
        Task {
            do { try await body() } catch { log.add(.fail, check, describe(error)) }
            busy = false
        }
    }

    private func describe(_ error: Error) -> String {
        if let ck = error as? CKError { return "CKError \(ck.code.rawValue) \(ck.code) – \(ck.localizedDescription)" }
        return String(describing: error)
    }

    // MARK: Schema (run once in Development, before deploying the schema to Production)

    /// Saves one sample of every record type the spike uses, in a throw-away zone, so CloudKit creates the types and fields
    /// in the Development schema. In Production this must fail: record types cannot be created there. Deploy the schema first.
    func seedSchema() {
        run("0 seed schema") { [self] in
            let zone = CKRecordZone.ID(zoneName: "spike-schema", ownerName: CKCurrentUserDefaultName)
            let db = container.privateCloudDatabase
            _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zone)], deleting: [])
            let result = CKRecord(recordType: "SpikeResult", recordID: CKRecord.ID(recordName: "seed-result", zoneID: zone))
            result["status"] = "done"
            result["changedAt"] = Date()
            result.encryptedValues["secretName"] = "Friend"
            // The sharing code stores everything in one record type (CloudKitBackend.recordType).
            let sharing = CKRecord(recordType: CloudKitBackend.recordType, recordID: CKRecord.ID(recordName: "seed-fs", zoneID: zone))
            CloudKitBackend.fill(sharing, kind: "seed", payload: Data("{}".utf8))   // payload is Bytes (List)
            let (saved, _) = try await db.modifyRecords(saving: [result, sharing], deleting: [])
            for (_, r) in saved { _ = try r.get() }
            _ = try await db.modifyRecordZones(saving: [], deleting: [zone])
            log.add(.pass, "0 seed schema", "SpikeResult and FSRecord(kind, payload) exist; seed zone deleted")
        }
    }

    // MARK: Both phones

    func checkAccount() {
        run("1 account") { [self] in
            let status = try await container.accountStatus()
            guard status == .available else { log.add(.fail, "1 account", "status \(status.rawValue)"); return }
            let id = try await container.userRecordID()
            myID = id.recordName
            log.add(.pass, "1 account", "my user record ID \(id.recordName)")
        }
    }

    // MARK: Phone A (owner)

    /// Member zone with one result record (plain + encrypted field), shared privately read-only with phone B.
    func aCreateMemberShare() {
        run("2 member share") { [self] in
            guard !otherID.isEmpty else { log.add(.fail, "2 member share", "paste phone B's ID first"); return }
            let db = container.privateCloudDatabase
            _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: memberZone)], deleting: [])
            let record = CKRecord(recordType: "SpikeResult", recordID: CKRecord.ID(recordName: resultName, zoneID: memberZone))
            record["status"] = "done"
            record["changedAt"] = Date()
            record.encryptedValues["secretName"] = "Friend 🌙"

            let share = CKShare(recordZoneID: memberZone)
            share[CKShare.SystemFieldKey.title] = "Fun Streak spike member zone"
            share.publicPermission = .none
            let participant = try await container.shareParticipant(forUserRecordID: CKRecord.ID(recordName: otherID))
            participant.permission = .readOnly
            share.addParticipant(participant)

            let (saved, _) = try await db.modifyRecords(saving: [record, share], deleting: [])
            for (_, result) in saved { _ = try result.get() }
            let url = try await fetchShareURL(zone: memberZone)
            memberShareURL = url
            log.add(.pass, "2 member share", "private, read-only participant added; URL \(url)")
        }
    }

    /// Hub zone shared privately: nobody gets in by the link alone. Phone B is looked up by its Apple ID email or phone
    /// and added read-only, the way the app's "Invite people" sheet does it (§19, U31).
    func aInviteByLookup() {
        run("5 private invite") { [self] in
            let lookup = inviteLookup.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lookup.isEmpty else { log.add(.fail, "5 private invite", "type phone B's Apple ID email or phone first"); return }
            let db = container.privateCloudDatabase
            _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: hubZone)], deleting: [])
            let share = CKShare(recordZoneID: hubZone)
            share[CKShare.SystemFieldKey.title] = "Fun Streak spike group"
            share.publicPermission = .none
            let participant = lookup.contains("@")
                ? try await container.shareParticipant(forEmailAddress: lookup)
                : try await container.shareParticipant(forPhoneNumber: lookup)
            participant.permission = .readOnly
            share.addParticipant(participant)
            let (saved, _) = try await db.modifyRecords(saving: [share], deleting: [])
            for (_, result) in saved { _ = try result.get() }
            hubShareURL = try await fetchShareURL(zone: hubZone)
            log.add(.pass, "5 private invite", "found and added read-only; publicPermission none; URL \(hubShareURL)")
        }
    }

    /// Who is on the hub share, with role and acceptance (U32, U33). Run after phone B accepts, and after phone C tries.
    func aListHubParticipants() {
        run("7 hub participants") { [self] in
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: hubZone)
            guard let share = try await container.privateCloudDatabase.record(for: id) as? CKShare else { throw CKError(.unknownItem) }
            let rows = share.participants.filter { $0.role != .owner }.map {
                "\($0.userIdentity.userRecordID?.recordName ?? "?") role \($0.role.rawValue) status \($0.acceptanceStatus.rawValue)"
            }
            log.add(.info, "7 hub participants", "public \(share.publicPermission.rawValue); " + (rows.isEmpty ? "none" : rows.joined(separator: "; ")))
        }
    }

    private func fetchShareURL(zone: CKRecordZone.ID) async throws -> String {
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)
        guard let share = try await container.privateCloudDatabase.record(for: id) as? CKShare, let url = share.url else {
            throw CKError(.unknownItem)
        }
        return url.absoluteString
    }

    /// Changes the result so phone B should get a silent push.
    func aChangeResult() {
        run("10 change result") { [self] in
            let id = CKRecord.ID(recordName: resultName, zoneID: memberZone)
            let record = try await container.privateCloudDatabase.record(for: id)
            record["status"] = (record["status"] as? String) == "done" ? "none" : "done"
            record["changedAt"] = Date()
            _ = try await container.privateCloudDatabase.save(record)
            log.add(.info, "10 change result", "status now \(record["status"] as? String ?? "?"); watch phone B for a push")
        }
    }

    func aRemoveParticipant() {
        run("11 remove participant") { [self] in
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: memberZone)
            guard let share = try await container.privateCloudDatabase.record(for: id) as? CKShare else { throw CKError(.unknownItem) }
            guard let p = share.participants.first(where: { $0.userIdentity.userRecordID?.recordName == otherID }) else {
                log.add(.fail, "11 remove participant", "phone B not in the share"); return
            }
            share.removeParticipant(p)
            let (saved, _) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            for (_, result) in saved { _ = try result.get() }
            log.add(.pass, "11 remove participant", "removed; now run 12 on phone B")
        }
    }

    func aDeleteZones() {
        run("13 delete zones") { [self] in
            _ = try await container.privateCloudDatabase.modifyRecordZones(saving: [], deleting: [memberZone, hubZone])
            log.add(.pass, "13 delete zones", "member and hub zones deleted; now run 14 on phone B")
        }
    }

    // MARK: Phone B (member)

    func bAccept() {
        run("3 accept") { [self] in
            guard let url = URL(string: pastedURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                log.add(.fail, "3 accept", "paste a share URL first"); return
            }
            let metadata = try await container.shareMetadata(for: url)
            _ = try await container.accept(metadata)
            let zone = metadata.share.recordID.zoneID
            UserDefaults.standard.set(zone.zoneName, forKey: "m0.zone.\(zone.zoneName)")
            UserDefaults.standard.set(zone.ownerName, forKey: "m0.owner")
            log.add(.pass, "3 accept", "accepted \(zone.zoneName) owned by \(zone.ownerName); role \(metadata.participantRole.rawValue), permission \(metadata.participantPermission.rawValue)")
        }
    }

    private func sharedZone(_ name: String) -> CKRecordZone.ID? {
        guard let owner = UserDefaults.standard.string(forKey: "m0.owner") else { return nil }
        return CKRecordZone.ID(zoneName: name, ownerName: owner)
    }

    func bReadResult() {
        let check = "4 read result"
        run(check) { [self] in
            guard let zone = sharedZone("spike-member") else { log.add(.fail, check, "accept the member share first"); return }
            let record = try await container.sharedCloudDatabase.record(for: CKRecord.ID(recordName: resultName, zoneID: zone))
            let status = record["status"] as? String ?? "nil"
            let secret = record.encryptedValues["secretName"] as? String
            log.add(.pass, check, "status \(status)")
            log.add(secret == "Friend 🌙" ? .pass : .fail, "4b encrypted field", "value \(secret ?? "nil")")
        }
    }

    /// Phone B tries to edit phone A's record. It must be refused.
    func bTryEdit() {
        busy = true
        Task {
            defer { busy = false }
            guard let zone = sharedZone("spike-member") else { log.add(.fail, "6 edit must fail", "accept the member share first"); return }
            do {
                let record = try await container.sharedCloudDatabase.record(for: CKRecord.ID(recordName: resultName, zoneID: zone))
                record["status"] = "failed"
                _ = try await container.sharedCloudDatabase.save(record)
                log.add(.fail, "6 edit must fail", "the edit was saved; read-only is NOT enforced")
            } catch {
                log.add(.pass, "6 edit must fail", "refused: \(describe(error))")
            }
        }
    }

    /// Phone C (a third Apple ID that was NOT invited) opens the forwarded hub link. It must be refused.
    func cTryForwardedLink() {
        busy = true
        Task {
            defer { busy = false }
            guard let url = URL(string: pastedURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                log.add(.fail, "21 forwarded link", "paste the hub URL first"); return
            }
            do {
                let metadata = try await container.shareMetadata(for: url)
                _ = try await container.accept(metadata)
                log.add(.fail, "21 forwarded link", "accepted by a person who was not invited")
            } catch {
                log.add(.pass, "21 forwarded link", "refused: \(describe(error))")
            }
        }
    }

    func bSubscribe() {
        run("9 subscribe") { [self] in
            let subscription = CKDatabaseSubscription(subscriptionID: "m0-shared")
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            _ = try await container.sharedCloudDatabase.save(subscription)
            UIApplication.shared.registerForRemoteNotifications()
            log.add(.pass, "9 subscribe", "shared-database subscription saved; push lines appear as INFO 'push received'")
        }
    }

    func bReadAfterRemoval() {
        busy = true
        Task {
            defer { busy = false }
            guard let zone = sharedZone("spike-member") else { log.add(.fail, "12 read after removal", "no member zone"); return }
            do {
                _ = try await container.sharedCloudDatabase.record(for: CKRecord.ID(recordName: resultName, zoneID: zone))
                log.add(.fail, "12 read after removal", "still readable after removal (stale access)")
            } catch {
                log.add(.pass, "12 read after removal", "refused: \(describe(error))")
            }
        }
    }

    func bCheckZonesGone() {
        busy = true
        Task {
            defer { busy = false }
            do {
                let zones = try await container.sharedCloudDatabase.allRecordZones().map(\.zoneID.zoneName)
                let left = zones.filter { $0.hasPrefix("spike-") }
                log.add(left.isEmpty ? .pass : .fail, "14 zones gone", left.isEmpty ? "no spike zones left" : "still listed: \(left)")
            } catch {
                log.add(.fail, "14 zones gone", describe(error))
            }
        }
    }

    /// Phone B leaves the hub share by deleting it from its shared database.
    func bLeaveHub() {
        run("15 leave") { [self] in
            guard let zone = sharedZone("spike-hub") else { log.add(.fail, "15 leave", "no hub zone"); return }
            _ = try await container.sharedCloudDatabase.deleteRecord(withID: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone))
            log.add(.pass, "15 leave", "left the hub share")
        }
    }
}

struct CloudKitSpikeView: View {
    @StateObject private var spike = CloudKitSpike()
    @ObservedObject private var log = SpikeLog.shared

    var body: some View {
        Form {
            Section {
                Text(verbatim: "Run on 2 iPhones with 2 Apple IDs. Follow docs/M0_SPIKE.md. Then send the log.")
                    .font(.callout)
                button("0 Seed schema (Development creates the types; TestFlight checks the deployed schema)", spike.seedSchema)
                button("1 Check iCloud account (both)", spike.checkAccount)
                LabeledContent("My ID") { Text(verbatim: spike.myID.isEmpty ? "–" : spike.myID).font(.caption2).textSelection(.enabled) }
                if !spike.myID.isEmpty { ShareLink(item: spike.myID) { Text(verbatim: "Send my ID") } }
                TextField(text: $spike.otherID, prompt: Text(verbatim: "Other phone's ID")) { Text(verbatim: "Other ID") }
                    .font(.caption)
                Button { spike.otherID = UIPasteboard.general.string ?? "" } label: { Text(verbatim: "Paste other phone's ID") }
            } header: { Text(verbatim: "Both phones") }

            Section {
                button("2 Create member zone + private read-only share", spike.aCreateMemberShare)
                shareRow("Send member share URL", spike.memberShareURL)
                TextField(text: $spike.inviteLookup, prompt: Text(verbatim: "Phone B's Apple ID email or phone")) { Text(verbatim: "Invite") }
                    .font(.caption).textInputAutocapitalization(.never).autocorrectionDisabled()
                button("5 Invite B privately (read-only, no public link)", spike.aInviteByLookup)
                shareRow("Send hub URL (to B, and forward it to C)", spike.hubShareURL)
                button("7 List hub participants (role, accepted)", spike.aListHubParticipants)
                button("10 Change result (B should get a push)", spike.aChangeResult)
                button("11 Remove B from member share", spike.aRemoveParticipant)
                button("13 Delete both zones", spike.aDeleteZones)
            } header: { Text(verbatim: "Phone A (owner)") }

            Section {
                TextField(text: $spike.pastedURL, prompt: Text(verbatim: "Share URL from phone A")) { Text(verbatim: "URL") }
                    .font(.caption)
                Button { spike.pastedURL = UIPasteboard.general.string ?? "" } label: { Text(verbatim: "Paste URL") }
                button("3 Accept pasted URL", spike.bAccept)
                button("4 Read A's result (+ encrypted field)", spike.bReadResult)
                button("6 Try to edit A's result (must fail)", spike.bTryEdit)
                button("9 Subscribe to shared database", spike.bSubscribe)
                button("12 Read after removal (must fail)", spike.bReadAfterRemoval)
                button("14 Check spike zones are gone", spike.bCheckZonesGone)
                button("15 Leave the hub share", spike.bLeaveHub)
            } header: { Text(verbatim: "Phone B (member)") }

            Section {
                Text(verbatim: "A third Apple ID that was not invited. Paste the forwarded hub URL above first.").font(.caption)
                button("21 Open the forwarded hub link (must fail)", spike.cTryForwardedLink)
            } header: { Text(verbatim: "Phone C (not invited)") }

            Section {
                Text(verbatim: log.summary)
                ShareLink(item: log.text) { Text(verbatim: "Send log") }
                Button(role: .destructive) { log.clear() } label: { Text(verbatim: "Clear log") }
                ForEach(log.lines.reversed()) { line in
                    VStack(alignment: .leading) {
                        Text(verbatim: "\(line.kind.rawValue) \(line.check)").font(.caption.bold())
                            .foregroundStyle(line.kind == .fail ? .red : line.kind == .pass ? .green : .secondary)
                        if !line.detail.isEmpty { Text(verbatim: line.detail).font(.caption2) }
                    }
                }
            } header: { Text(verbatim: "Log") }
        }
        .disabled(spike.busy)
        .navigationTitle(Text(verbatim: "CloudKit spike"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: title) }
    }

    @ViewBuilder private func shareRow(_ title: String, _ url: String) -> some View {
        if !url.isEmpty { ShareLink(item: url) { Text(verbatim: title) } }
    }
}
#endif
