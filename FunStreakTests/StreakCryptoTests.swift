import CryptoKit
import Security
import XCTest
@testable import FunStreak

/// Plan B P1: keys, sealed boxes, signed hubs, sealed join requests, key wraps, the invite link, the key store.
final class StreakCryptoTests: XCTestCase {
    private let ctx = BoxContext(tag: "t", recordName: "r", kind: "member", generation: 1, epoch: 0)

    // MARK: Boxes

    func testABoxOpensWithTheRightKeyAndContextOnly() throws {
        let k = StreakKey.random()
        let plain = Data(#"{"name":"读书","days":[1,2,3]}"#.utf8)
        let sealed = try Box.seal(plain, key: k.encKey, context: ctx)
        XCTAssertEqual(try Box.open(sealed, key: k.encKey, context: ctx), plain)
        XCTAssertThrowsError(try Box.open(sealed, key: StreakKey.random().encKey, context: ctx), "wrong key")
        var moved = ctx; moved.recordName = "other"
        XCTAssertThrowsError(try Box.open(sealed, key: k.encKey, context: moved), "moved to another record")
        var kind = ctx; kind.kind = "hub"
        XCTAssertThrowsError(try Box.open(sealed, key: k.encKey, context: kind), "other kind")
        var gen = ctx; gen.generation = 2
        XCTAssertThrowsError(try Box.open(sealed, key: k.encKey, context: gen), "other generation")
        var epoch = ctx; epoch.epoch = 1
        XCTAssertThrowsError(try Box.open(sealed, key: k.encKey, context: epoch), "other epoch")
        XCTAssertFalse(String(decoding: sealed, as: UTF8.self).contains("读书"))
    }

    func testPaddingHidesSmallSizeDifferencesAndUnpadsExactly() throws {
        for n in [0, 1, 100, 507, 508, 509, 2000] {
            let d = Data((0..<n).map { UInt8($0 % 251) })
            let padded = try Box.pad(d)
            XCTAssertEqual(padded.count % Box.bucket, 0)
            XCTAssertEqual(try Box.unpad(padded), d, "n = \(n)")
        }
        XCTAssertEqual(try Box.pad(Data(count: 10)).count, try Box.pad(Data(count: 400)).count, "same bucket")
        XCTAssertThrowsError(try Box.unpad(Data(count: 100)), "not a bucket")
        var bad = try Box.pad(Data([1, 2, 3])); bad[0] = 0xFF
        XCTAssertThrowsError(try Box.unpad(bad), "length past the end")
        var tail = try Box.pad(Data([1, 2, 3])); tail[tail.count - 1] = 1
        XCTAssertThrowsError(try Box.unpad(tail), "non-zero padding")
    }

    func testATooLargeBoxIsRefused() {
        let random = Data((0..<950_000).map { _ in UInt8.random(in: 0...255) })   // incompressible
        XCTAssertThrowsError(try Box.seal(random, key: StreakKey.random().encKey, context: ctx)) {
            XCTAssertEqual($0 as? StreakCryptoError, .tooLarge)
        }
    }

    // MARK: Keys and tags

    func testTagsAreStableOpaqueAndDifferPerGenerationAndSecret() {
        let raw = Data(repeating: 7, count: 32)
        let g1 = StreakKey(raw: raw, generation: 1), g2 = StreakKey(raw: raw, generation: 2)
        XCTAssertEqual(g1.tag, StreakKey(raw: raw, generation: 1).tag)
        XCTAssertEqual(g1.tag.count, 32)
        XCTAssertNotEqual(g1.tag, g2.tag, "a new generation has a new tag")
        XCTAssertNotEqual(g1.tag, InviteSecret(raw: raw).joinTag, "the join tag is never a streak tag")
        XCTAssertNotEqual(StreakKey.random().tag, StreakKey.random().tag)
        XCTAssertNotEqual(InviteSecret(raw: raw).requestTag, InviteSecret(raw: raw).joinTag, "requests have their own tag")
        XCTAssertNotEqual(InviteSecret(raw: raw).requestTag, g1.tag)
    }

    func testTheEncryptionKeyIsNotTheRawKey() {
        let k = StreakKey.random()
        XCTAssertNotEqual(k.encKey.withUnsafeBytes { Data($0) }, k.raw)
    }

    // MARK: Identities, sealed-to-key, wraps

    func testAnIdentityRoundTripsThroughStorage() throws {
        let id = StreakIdentity.random()
        let back = try StreakIdentity(stored: id.stored)
        XCTAssertEqual(back.signingPublic, id.signingPublic)
        XCTAssertEqual(back.agreementPublic, id.agreementPublic)
        XCTAssertThrowsError(try StreakIdentity(stored: Data(count: 10)))
    }

    func testAJoinRequestOpensOnlyForTheOwner() throws {
        let owner = StreakIdentity.random(), stranger = StreakIdentity.random()
        let request = Data(#"{"name":"Sam"}"#.utf8)
        let sealed = try SealedToKey.seal(request, to: owner.agreementPublic, purpose: "join")
        XCTAssertEqual(try SealedToKey.open(sealed, with: owner.agreement, purpose: "join"), request)
        XCTAssertThrowsError(try SealedToKey.open(sealed, with: stranger.agreement, purpose: "join"), "another link holder")
        XCTAssertThrowsError(try SealedToKey.open(sealed, with: owner.agreement, purpose: "wrap"), "other purpose")
        XCTAssertNotEqual(try SealedToKey.seal(request, to: owner.agreementPublic, purpose: "join"), sealed, "fresh ephemeral key")
    }

    func testTheStreakKeyIsWrappedForOneMemberOnly() throws {
        let member = StreakIdentity.random(), removed = StreakIdentity.random()
        let k2 = StreakKey.random(generation: 2)
        let streak = UUID()
        let wrapped = try SealedToKey.wrap(k2, for: member.agreementPublic, streak: streak)
        XCTAssertEqual(try SealedToKey.unwrap(wrapped, with: member.agreement, streak: streak), k2)
        XCTAssertThrowsError(try SealedToKey.unwrap(wrapped, with: removed.agreement, streak: streak), "a removed person cannot unwrap")
        XCTAssertThrowsError(try SealedToKey.unwrap(wrapped, with: member.agreement, streak: UUID()), "bound to its streak")
    }

    /// Code review #1: a tiny sealed box that inflates to 50 MB is refused before inflating.
    func testAZlibBombIsRefusedBeforeItInflates() throws {
        let key = SymmetricKey(size: .bits256)
        let ctx = BoxContext(tag: "t", recordName: "r", kind: "member", generation: 1)
        let bomb = Data(count: 50_000_000)
        // Build the sealed box by hand: honest header (50 MB) would be refused, so also try a lying header.
        let deflated = try (bomb as NSData).compressed(using: .zlib) as Data
        XCTAssertLessThan(deflated.count, 900_000)
        for declared in [UInt32(bomb.count), UInt32(1000)] {
            var payload = Data()
            withUnsafeBytes(of: declared.bigEndian) { payload.append(contentsOf: $0) }
            payload.append(deflated)
            let sealed = try ChaChaPoly.seal(try Box.pad(payload), using: key, authenticating: ctx.aad).combined
            XCTAssertThrowsError(try Box.open(sealed, key: key, context: ctx), "declared \(declared)")
        }
        XCTAssertThrowsError(try Box.seal(Data(count: Box.maxPlain + 1), key: key, context: ctx))
        XCTAssertEqual(try Box.open(try Box.seal(Data("ok".utf8), key: key, context: ctx), key: key, context: ctx), Data("ok".utf8))
    }

    /// Test gap 10: an all-zero (low-order) ephemeral key is refused.
    func testALowOrderEphemeralKeyIsRefused() {
        let me = StreakIdentity.random()
        let forged = Data(count: 32) + Data(count: 48)
        XCTAssertThrowsError(try SealedToKey.open(forged, with: me.agreement, purpose: "join"))
    }

    // MARK: Signed hubs (review blocker 2)

    func testOnlyTheExpectedSignerMakesAValidHub() throws {
        let owner = StreakIdentity.random(), forger = StreakIdentity.random()
        let sealed = try Box.seal(Data("hub".utf8), key: StreakKey.random().encKey, context: ctx)
        let hub = try SignedEnvelope.sign(sealed: sealed, tag: "t", generation: 1, epoch: 3, by: owner)
        XCTAssertTrue(hub.isValid(tag: "t", expectedSigner: owner.signingPublic))
        XCTAssertFalse(hub.isValid(tag: "t", expectedSigner: forger.signingPublic), "not the pinned owner")
        XCTAssertFalse(hub.isValid(tag: "other", expectedSigner: owner.signingPublic), "moved to another streak")

        var older = hub; older.epoch = 2
        XCTAssertFalse(older.isValid(tag: "t", expectedSigner: owner.signingPublic), "epoch is signed")
        var swapped = hub; swapped.sealed = try Box.seal(Data("evil".utf8), key: StreakKey.random().encKey, context: ctx)
        XCTAssertFalse(swapped.isValid(tag: "t", expectedSigner: owner.signingPublic), "content is signed")
        // A forger signs with their own key and claims to be the owner: the signature does not match the claimed key.
        var claimed = try SignedEnvelope.sign(sealed: sealed, tag: "t", generation: 1, epoch: 4, by: forger)
        claimed.signer = owner.signingPublic
        XCTAssertFalse(claimed.isValid(tag: "t", expectedSigner: owner.signingPublic))

        let back = try SignedEnvelope.decode(hub.encoded())
        XCTAssertEqual(back, hub)
        XCTAssertThrowsError(try SignedEnvelope.decode(Data("junk".utf8)))
    }

    // MARK: Invite link (review blocker 1: no streak key in it)

    func testTheLinkCarriesTheInviteSecretAndOwnerKeyOnly() throws {
        let owner = StreakIdentity.random()
        let link = JoinLink(secret: .random(), ownerSigningKey: owner.signingPublic, ownerUserID: "_0123456789abcdef0123456789abcdef")
        XCTAssertEqual(JoinLink.parse(link.webURL), link)
        XCTAssertEqual(JoinLink.parse(link.appURL), link)
        XCTAssertTrue(link.webURL.absoluteString.hasPrefix("https://christinezh0u.github.io/j#v1."))
        XCTAssertTrue(link.appURL.absoluteString.hasPrefix("funstreak://join#v1."))
        XCTAssertNil(link.webURL.query, "nothing secret outside the fragment")
        XCTAssertLessThan(link.url.absoluteString.count, 200)
        XCTAssertEqual(JoinLink.parse(link.url)?.ownerUserID, "_0123456789abcdef0123456789abcdef")
        let withSlash = URL(string: "https://christinezh0u.github.io/j/#\(link.fragment)")!
        XCTAssertEqual(JoinLink.parse(withSlash), link, "GitHub Pages redirects /j to /j/")
    }

    /// D2: funstreak:// only. A pasted whole message (en or zh) still finds the link.
    func testAPastedMessageFindsTheLink() {
        let link = JoinLink(secret: .random(), ownerSigningKey: StreakIdentity.random().signingPublic, ownerUserID: "_0123456789abcdef0123456789abcdef")
        XCTAssertEqual(link.url, link.appURL)
        let en = "Join my shared streak \"Read\" on Fun Streak. Open this link on your iPhone: \(link.url.absoluteString).  Don't have the app yet?"
        let zh = "加入我在 Fun Streak 上的共同打卡“读书”。在 iPhone 上打开这个链接：\n\(link.url.absoluteString)\n还没有这个 App？"
        XCTAssertEqual(JoinLink.parse(text: en), link)
        XCTAssertEqual(JoinLink.parse(text: zh), link)
        XCTAssertEqual(JoinLink.parse(text: "  \(link.url.absoluteString)  "), link)
        XCTAssertNil(JoinLink.parse(text: "no link here"))
    }

    func testGarbledOrForeignLinksAreRefused() {
        let good = JoinLink(secret: .random(), ownerSigningKey: StreakIdentity.random().signingPublic).fragment
        for bad in ["https://evil.example/j#\(good)",
                    "https://christinezh0u.github.io/other#\(good)",
                    "https://christinezh0u.github.io/j",
                    "https://christinezh0u.github.io/j#v2.\(good.dropFirst(3))",
                    "https://christinezh0u.github.io/j#v1.abc.def",
                    "https://christinezh0u.github.io/j#v1.\(good.dropFirst(3)).extra",
                    "funstreak://other#\(good)",
                    "http://christinezh0u.github.io/j#\(good)",
                    "https://christinezh0u.github.io/j#v1.!!!!.????",
                    "funstreak://join#\(good.split(separator: ".").prefix(3).joined(separator: "."))",           // no owner part
                    "funstreak://join#\(good.split(separator: ".").prefix(3).joined(separator: ".")).\(JoinLink.b64url(Data("a b".utf8)))"] {
            XCTAssertNil(URL(string: bad).flatMap(JoinLink.parse), bad)
        }
    }

    // MARK: Key store (review blocker 3)

    func testTheInMemoryStoreKeepsListsAndDeletes() throws {
        let s = InMemoryKeyStore(), id = UUID()
        try s.set(Data([1]), for: KeyAccount.streakKey(id, generation: 1))
        try s.set(Data([2]), for: KeyAccount.identity(id))
        XCTAssertEqual(s.get(KeyAccount.streakKey(id, generation: 1)), Data([1]))
        XCTAssertEqual(s.accounts(prefix: "k.").count, 1)
        s.delete(KeyAccount.identity(id))
        XCTAssertNil(s.get(KeyAccount.identity(id)))
    }

    func testTheKeychainStoreWritesSynchronizableItems() throws {
        let store = KeychainKeyStore(service: "com.christinezhou.funstreak.tests.\(UUID().uuidString)")
        do { try store.set(Data([9, 9]), for: "k.test.1") } catch KeyStoreError.keychain(let status) where status == errSecMissingEntitlement {
            throw XCTSkip("the test host has no keychain entitlement on this simulator")
        }
        defer { store.delete("k.test.1") }
        XCTAssertEqual(store.get("k.test.1"), Data([9, 9]))
        try store.set(Data([7]), for: "k.test.1")
        XCTAssertEqual(store.get("k.test.1"), Data([7]), "update, not a second item")
        XCTAssertEqual(store.accounts(prefix: "k.test"), ["k.test.1"])
        // The item is synchronizable and not this-device-only.
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: store.service,
                                kSecAttrAccount as String: "k.test.1", kSecAttrSynchronizable as String: kCFBooleanTrue as Any,
                                kSecReturnAttributes as String: true]
        var out: AnyObject?
        XCTAssertEqual(SecItemCopyMatching(q as CFDictionary, &out), errSecSuccess)
        let attrs = out as? [String: Any]
        XCTAssertEqual(attrs?[kSecAttrAccessible as String] as? String, kSecAttrAccessibleAfterFirstUnlock as String)
    }
}
