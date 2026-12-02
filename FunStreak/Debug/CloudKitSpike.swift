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
    @Published var doorShareURL = UserDefaults.standard.string(forKey: "m0.doorShareURL") ?? "" {
        didSet { UserDefaults.standard.set(doorShareURL, forKey: "m0.doorShareURL") }
    }
    @Published var pastedURL = UserDefaults.standard.string(forKey: "m0.pastedURL") ?? "" {
        didSet { UserDefaults.standard.set(pastedURL, forKey: "m0.pastedURL") }
    }

    private let memberZone = CKRecordZone.ID(zoneName: "spike-member", ownerName: CKCurrentUserDefaultName)
    private let doorZone = CKRecordZone.ID(zoneName: "spike-door", ownerName: CKCurrentUserDefaultName)
    private let resultName = "spike-result"
    private let requestName = "spike-join-request"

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
            result.encryptedValues["secretName"] = "Mom"
            let request = CKRecord(recordType: "SpikeJoinRequest", recordID: CKRecord.ID(recordName: "seed-request", zoneID: zone))
            request["displayName"] = "Phone B"
            // The sharing code stores everything in one record type (CloudKitBackend.recordType).
            let sharing = CKRecord(recordType: CloudKitBackend.recordType, recordID: CKRecord.ID(recordName: "seed-fs", zoneID: zone))
            sharing["kind"] = "seed"
            sharing["payload"] = Data("{}".utf8)
            let (saved, _) = try await db.modifyRecords(saving: [result, request, sharing], deleting: [])
            for (_, r) in saved { _ = try r.get() }
            _ = try await db.modifyRecordZones(saving: [], deleting: [zone])
            log.add(.pass, "0 seed schema", "SpikeResult, SpikeJoinRequest and FSRecord(kind, payload) exist; seed zone deleted")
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
            record.encryptedValues["secretName"] = "Mom 🌙"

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

    /// Door zone shared to anyone with the link, read-write (how a joiner sends a request).
    func aCreateDoorShare() {
        run("5 door share") { [self] in
            let db = container.privateCloudDatabase
            _ = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: doorZone)], deleting: [])
            let share = CKShare(recordZoneID: doorZone)
            share[CKShare.SystemFieldKey.title] = "Fun Streak spike door"
            share.publicPermission = .readWrite
            let (saved, _) = try await db.modifyRecords(saving: [share], deleting: [])
            for (_, result) in saved { _ = try result.get() }
            doorShareURL = try await fetchShareURL(zone: doorZone)
            log.add(.pass, "5 door share", "public read-write; URL \(doorShareURL)")
        }
    }

    private func fetchShareURL(zone: CKRecordZone.ID) async throws -> String {
        let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone)
        guard let share = try await container.privateCloudDatabase.record(for: id) as? CKShare, let url = share.url else {
            throw CKError(.unknownItem)
        }
        return url.absoluteString
    }

    /// Reads phone B's join request; CloudKit's own creator field must name phone B.
    func aReadJoinRequest() {
        run("7 read request") { [self] in
            let id = CKRecord.ID(recordName: requestName, zoneID: doorZone)
            let record = try await container.privateCloudDatabase.record(for: id)
            let creator = record.creatorUserRecordID?.recordName ?? "nil"
            let modifier = record.lastModifiedUserRecordID?.recordName ?? "nil"
            let expected = otherID
            if creator == expected {
                log.add(.pass, "7 read request", "creator = phone B (\(creator)), lastModified = \(modifier)")
            } else {
                log.add(.fail, "7 read request", "creator \(creator), lastModified \(modifier), expected \(expected)")
            }
        }
    }

    /// Closes the door after the first join, like the real app will.
    func aCloseDoor() {
        run("8 close door") { [self] in
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: doorZone)
            guard let share = try await container.privateCloudDatabase.record(for: id) as? CKShare else { throw CKError(.unknownItem) }
            share.publicPermission = .none
            let (saved, _) = try await container.privateCloudDatabase.modifyRecords(saving: [share], deleting: [])
            for (_, result) in saved { _ = try result.get() }
            let people = share.participants.filter { $0.role != .owner }.count
            log.add(.pass, "8 close door", "publicPermission none; \(people) non-owner participant(s) still listed")
        }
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
            _ = try await container.privateCloudDatabase.modifyRecordZones(saving: [], deleting: [memberZone, doorZone])
            log.add(.pass, "13 delete zones", "member and door zones deleted; now run 14 on phone B")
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
            log.add(secret == "Mom 🌙" ? .pass : .fail, "4b encrypted field", "value \(secret ?? "nil")")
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

    func bWriteRequest() {
        run("6b write request") { [self] in
            guard let zone = sharedZone("spike-door") else { log.add(.fail, "6b write request", "accept the door link first"); return }
            let record = CKRecord(recordType: "SpikeJoinRequest", recordID: CKRecord.ID(recordName: requestName, zoneID: zone))
            record["displayName"] = "Phone B"
            _ = try await container.sharedCloudDatabase.save(record)
            log.add(.pass, "6b write request", "join request written into the door zone")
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

    /// Phone B leaves the door share by deleting it from its shared database.
    func bLeaveDoor() {
        run("15 leave") { [self] in
            guard let zone = sharedZone("spike-door") else { log.add(.fail, "15 leave", "no door zone"); return }
            _ = try await container.sharedCloudDatabase.deleteRecord(withID: CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zone))
            log.add(.pass, "15 leave", "left the door share")
        }
    }
}

/// Logs silent pushes for check 9-10. DEBUG builds only.
final class SpikeAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        SpikeLog.shared.add(.info, "push", "registered for remote notifications")
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        SpikeLog.shared.add(.fail, "push", "registration failed: \(error.localizedDescription)")
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        let note = CKNotification(fromRemoteNotificationDictionary: userInfo)
        SpikeLog.shared.add(.pass, "10b push received", "type \(note?.notificationType.rawValue ?? -1), subscription \(note?.subscriptionID ?? "nil")")
        completionHandler(.newData)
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
                button("5 Create door (link, read-write)", spike.aCreateDoorShare)
                shareRow("Send door URL", spike.doorShareURL)
                button("7 Read B's join request", spike.aReadJoinRequest)
                button("8 Close the door", spike.aCloseDoor)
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
                button("6b Write join request into door", spike.bWriteRequest)
                button("9 Subscribe to shared database", spike.bSubscribe)
                button("12 Read after removal (must fail)", spike.bReadAfterRemoval)
                button("14 Check spike zones are gone", spike.bCheckZonesGone)
                button("15 Leave the door share", spike.bLeaveDoor)
            } header: { Text(verbatim: "Phone B (member)") }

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
