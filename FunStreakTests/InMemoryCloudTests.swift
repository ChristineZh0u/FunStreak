import XCTest
@testable import FunStreak

/// M3: the fake cloud must follow the CloudKit rules the group logic relies on.
final class InMemoryCloudTests: XCTestCase {
    private let cloud = InMemoryCloud(now: { Date(timeIntervalSince1970: 1_000) })

    private func draft(_ zone: ZoneRef, _ name: String = "r1", _ text: String = "x") -> RecordDraft {
        RecordDraft(zone: zone, name: name, kind: "test", payload: Data(text.utf8))
    }

    func testOwnerWritesAndReadsOwnZone() async throws {
        let a = cloud.backend(for: "A")
        let zone = try await a.ensureZone("z")
        try await a.save([draft(zone)])
        let recs = await a.records(in: zone)
        XCTAssertEqual(recs.map(\.name), ["r1"])
        XCTAssertEqual(recs.first?.creator, "A")
        XCTAssertEqual(recs.first?.lastModifiedBy, "A")
    }

    func testReadOnlyParticipantCannotWrite() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B")
        let zone = try await a.ensureZone("z")
        try await a.save([draft(zone, "r1", "mine")])
        _ = try await a.createShare(zone: zone, publicPermission: .none, title: "t")
        try await a.addParticipant("B", to: zone, permission: .readOnly)
        let url = await a.shareURL(for: zone)!
        let accepted = try await b.acceptShare(url)
        XCTAssertEqual(accepted, zone)
        let seen = await b.records(in: zone)
        XCTAssertEqual(seen.map(\.name), ["r1"])
        do {
            try await b.save([draft(zone, "r1", "forged")])
            XCTFail("a read-only participant must not write")
        } catch let e as BackendError { XCTAssertEqual(e, .permissionDenied(zone)) }
        XCTAssertEqual(cloud.refusedWrites.count, 1)
        try await a.sync()
        let afterSync = await a.records(in: zone)
        XCTAssertEqual(String(decoding: afterSync[0].payload, as: UTF8.self), "mine")
    }

    func testPrivateShareNeedsInvitationPublicShareDoesNot() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B"), c = cloud.backend(for: "C")
        let priv = try await a.ensureZone("priv")
        let pub = try await a.ensureZone("pub")
        let privURL = try await a.createShare(zone: priv, publicPermission: .none, title: "p")
        let pubURL = try await a.createShare(zone: pub, publicPermission: .readWrite, title: "q")
        do { _ = try await b.acceptShare(privURL); XCTFail("uninvited") } catch let e as BackendError { XCTAssertEqual(e, .notInvited) }
        try await a.addParticipant("B", to: priv, permission: .readOnly)
        _ = try await b.acceptShare(privURL)
        _ = try await c.acceptShare(pubURL)                 // anyone with the link
        try await c.save([draft(pub, "request", "hi")])     // read-write through the public share
        try await a.sync()
        let got = await a.records(in: pub)
        XCTAssertEqual(got.first?.creator, "C")              // the server says who wrote it
    }

    // Real CloudKit drops every PUBLIC participant when publicPermission becomes .none (review point 1, H1).
    // Someone the owner added by user ID (invited) survives. The old fake kept link-joiners; this asserts the fix.
    func testSettingPublicPermissionNoneDropsLinkJoinersButKeepsInvited() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B"), c = cloud.backend(for: "C")
        let zone = try await a.ensureZone("z")
        let url = try await a.createShare(zone: zone, publicPermission: .readWrite, title: "d")
        _ = try await b.acceptShare(url)                              // B joined by the public link (not invited)
        try await a.addParticipant("C", to: zone, permission: .readOnly)   // C was added by the owner (invited)
        _ = try await c.acceptShare(url)

        try await a.setPublicPermission(.none, zone: zone)
        let people = try await a.participants(of: zone)
        XCTAssertEqual(Set(people.map(\.userID)), ["C"], "the link joiner B is dropped, the invited C stays")
        // B has lost access; C still reads.
        try await b.sync(); try await c.sync()
        let bZones = await b.visibleZones()
        let cZones = await c.visibleZones()
        XCTAssertTrue(bZones.isEmpty)
        XCTAssertEqual(cZones, [zone])
    }

    func testOneSharePerZone() async throws {
        let a = cloud.backend(for: "A")
        let zone = try await a.ensureZone("z")
        _ = try await a.createShare(zone: zone, publicPermission: .none, title: "t")
        do { _ = try await a.createShare(zone: zone, publicPermission: .none, title: "t"); XCTFail() }
        catch let e as BackendError { XCTAssertEqual(e, .alreadyShared(zone)) }
    }

    func testDelayedDeliveryUntilTheReaderSyncs() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B")
        let zone = try await a.ensureZone("z")
        let url = try await a.createShare(zone: zone, publicPermission: .readOnly, title: "t")
        _ = try await b.acceptShare(url)
        try await a.save([draft(zone, "news")])
        var before = await b.records(in: zone)
        XCTAssertTrue(before.isEmpty)                         // written on the server, not yet on B's phone
        try await b.sync()
        before = await b.records(in: zone)
        XCTAssertEqual(before.map(\.name), ["news"])
    }

    func testZoneDeletionReachesOthersOnTheirNextSync() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B")
        let zone = try await a.ensureZone("z")
        let url = try await a.createShare(zone: zone, publicPermission: .readOnly, title: "t")
        _ = try await b.acceptShare(url)
        var visible = await b.visibleZones()
        XCTAssertEqual(visible, [zone])
        try await a.deleteZone(zone)
        visible = await b.visibleZones()
        XCTAssertEqual(visible, [zone])                       // B has not heard yet
        var iterator = b.updates.makeAsyncIterator()
        try await b.sync()
        visible = await b.visibleZones()
        XCTAssertTrue(visible.isEmpty)
        // The stream also says which zones went away (the first update is B's own accept-time change, so read until we see it).
        var removed: Set<ZoneRef>?
        while let u = await iterator.next() { if case .zonesRemoved(let z) = u { removed = z; break } }
        XCTAssertEqual(removed, [zone])
    }

    func testRemovedParticipantAndLeaverLoseTheZone() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B"), c = cloud.backend(for: "C")
        let zone = try await a.ensureZone("z")
        let url = try await a.createShare(zone: zone, publicPermission: .none, title: "t")
        try await a.addParticipant("B", to: zone, permission: .readOnly)
        try await a.addParticipant("C", to: zone, permission: .readOnly)
        try await a.addParticipant("C", to: zone, permission: .readOnly)   // adding twice is harmless
        _ = try await b.acceptShare(url)
        _ = try await c.acceptShare(url)
        try await a.removeParticipant("B", from: zone)
        try await c.leave(zone: zone)
        try await b.sync()
        try await c.sync()
        let b1 = await b.visibleZones(), c1 = await c.visibleZones()
        XCTAssertTrue(b1.isEmpty)
        XCTAssertTrue(c1.isEmpty)
        let people = try await a.participants(of: zone)
        XCTAssertTrue(people.isEmpty)
    }

    func testOnlyOwnerCreatesSharesDeletesAndAddsPeople() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B")
        let zone = try await a.ensureZone("z")
        _ = try await a.createShare(zone: zone, publicPermission: .readWrite, title: "t")
        let url = await a.shareURL(for: zone)!
        _ = try await b.acceptShare(url)
        do { try await b.deleteZone(zone); XCTFail() } catch let e as BackendError { XCTAssertEqual(e, .notOwner(zone)) }
        do { try await b.addParticipant("B", to: zone, permission: .readWrite); XCTFail() } catch let e as BackendError { XCTAssertEqual(e, .notOwner(zone)) }
    }

    func testOfflineWritesQueueAndFlushOnSync() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B")
        let zone = try await a.ensureZone("z")
        let url = try await a.createShare(zone: zone, publicPermission: .readOnly, title: "t")
        _ = try await b.acceptShare(url)
        a.isOffline = true
        try await a.save([draft(zone, "later")])
        let own = await a.records(in: zone)
        XCTAssertEqual(own.map(\.name), ["later"])            // my own phone shows it
        do { try await a.sync(); XCTFail() } catch let e as BackendError { XCTAssertEqual(e, .offline) }
        try await b.sync()
        var seen = await b.records(in: zone)
        XCTAssertTrue(seen.isEmpty)
        a.isOffline = false
        try await a.sync()
        try await b.sync()
        seen = await b.records(in: zone)
        XCTAssertEqual(seen.map(\.name), ["later"])
    }

    func testOfflineWriteByReadOnlyParticipantIsRefusedWhenFlushed() async throws {
        let a = cloud.backend(for: "A"), b = cloud.backend(for: "B")
        let zone = try await a.ensureZone("z")
        let url = try await a.createShare(zone: zone, publicPermission: .readOnly, title: "t")
        _ = try await b.acceptShare(url)
        b.isOffline = true
        try await b.save([draft(zone, "forged")])
        b.isOffline = false
        try await b.sync()
        XCTAssertEqual(b.failedQueuedWrites, [.permissionDenied(zone)])
        let onServer = cloud.zones[zone]?.records.count
        XCTAssertEqual(onServer, 0)
    }

    func testAccountSwitchDropsTheLocalCopyAndSignsOutIsNoAccount() async throws {
        let a = cloud.backend(for: "A")
        let zone = try await a.ensureZone("z")
        try await a.save([draft(zone)])
        var iterator = a.updates.makeAsyncIterator()
        a.switchAccount(to: "A2")
        let update = await iterator.next()
        XCTAssertEqual(update, .accountChanged(currentUser: "A2"))
        let visible = await a.visibleZones()
        XCTAssertTrue(visible.isEmpty)
        a.switchAccount(to: nil)
        let status = await a.accountStatus()
        XCTAssertEqual(status, .noAccount)
    }
}
