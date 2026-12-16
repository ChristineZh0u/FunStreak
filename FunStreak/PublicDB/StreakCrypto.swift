import Compression
import CryptoKit
import Foundation

/// Plan B (docs/PUBLIC_DB_PLAN.md V2.1): everything a public-DB record carries is sealed here. Nothing in this file
/// logs keys or plaintext. Pure value code, no CloudKit.
enum StreakCryptoError: Error, Equatable {
    case badPadding
    case badEnvelope
    case badSignature
    case badKey
    case tooLarge
}

/// The streak key `K` of one generation. Approved members only; never written into any record or link.
struct StreakKey: Equatable {
    let raw: Data            // 32 bytes
    let generation: Int

    static func random(generation: Int = 1) -> StreakKey {
        StreakKey(raw: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, generation: generation)
    }

    init(raw: Data, generation: Int) { self.raw = raw; self.generation = generation }

    var encKey: SymmetricKey { StreakKDF.derive(raw, info: "fs-enc-v2|g\(generation)") }
    /// The one queryable value of every record of this streak and generation (32 hex chars).
    var tag: String { StreakKDF.tag(raw, info: "fs-tag-v2|g\(generation)") }
    /// P9: photo records' tag (never queried; keeps the AAD and schema uniform) and their deterministic names.
    var photoTag: String { StreakKDF.tag(raw, info: "fs-photo-tag-v1|g\(generation)") }
    /// Feed F3: each person's reactions record (likes) carries this tag; found per creator, never by an open query.
    var reactTag: String { StreakKDF.tag(raw, info: "fs-react-tag-v1|g\(generation)") }
    /// Feed comments: their own tag, so a build that only knows likes never sees (or deletes) a comments record.
    var commentTag: String { StreakKDF.tag(raw, info: "fs-cmt-tag-v1|g\(generation)") }
    func photoName(user: UserID, day: LocalDay) -> String { "p-" + StreakKDF.tag(raw, info: "fs-photo-name-v1|\(user)|\(day)") }
}

/// The invite secret `Kj`: lets a link holder find and open the invite record and nothing else.
struct InviteSecret: Equatable {
    let raw: Data            // 32 bytes

    static func random() -> InviteSecret { InviteSecret(raw: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }

    var encKey: SymmetricKey { StreakKDF.derive(raw, info: "fs-join-enc-v2") }
    var joinTag: String { StreakKDF.tag(raw, info: "fs-join-tag-v2") }
    /// Join requests live under their own tag, so an alert on it never fires for the owner's own invite record
    /// (docs/NOTIFY_JOIN_PLAN.md 2.1).
    var requestTag: String { StreakKDF.tag(raw, info: "fs-req-tag-v1") }
}

/// The per-request answer tags (docs/NOTIFY_JOIN_PLAN.md 3.1). Made from a secret only the owner and that one joiner can
/// compute (key agreement between the owner's key and the request's key), so nobody else can fire an alert at them.
enum AnswerTags {
    static func make(mine: Curve25519.KeyAgreement.PrivateKey, theirs: Data, request: String) -> (yes: String, no: String)? {
        guard let pub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: pub) else { return nil }
        let raw = secret.withUnsafeBytes { Data($0) }
        guard raw.contains(where: { $0 != 0 }) else { return nil }          // a low-order key gives an all-zero secret
        return (StreakKDF.tag(raw, info: "fs-ans-yes-v1|\(request)"), StreakKDF.tag(raw, info: "fs-ans-no-v1|\(request)"))
    }

    /// The record name of the answer, the same for both sides and for a repeated answer.
    static func recordName(_ tag: String) -> String { "a-" + String(tag.prefix(40)) }
}

enum StreakKDF {
    /// HKDF-SHA256, no salt, one distinct `info` per use (review finding 15).
    static func derive(_ secret: Data, info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), info: Data(info.utf8), outputByteCount: 32)
    }

    static func tag(_ secret: Data, info: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(info.utf8), using: SymmetricKey(data: secret))
        return Data(mac).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// What binds a sealed box to its place: a box cannot be moved to another record, kind, streak or generation.
struct BoxContext: Equatable {
    var tag: String
    var recordName: String
    var kind: String
    var generation: Int
    var epoch: Int = 0

    var aad: Data { Data("fs-box-v2|\(tag)|\(recordName)|\(kind)|\(generation)|\(epoch)".utf8) }
}

/// Sealing: zlib, then a length-prefixed pad to a 512-byte bucket, then ChaChaPoly with the context as AAD.
enum Box {
    static let bucket = 512
    /// Well under CloudKit's 1 MB record limit (review finding 14).
    static let maxSealed = 900_000

    /// P9 photos: 16 KB buckets (sizes land in a few steps) and a 300 KB cap readers also enforce.
    static let photoBucket = 16_384
    static let maxPhotoSealed = 300_000
    /// Caps on the UNCOMPRESSED size, checked before inflating (code review #1: a small zlib stream can expand to
    /// hundreds of MB). Hub, member and invite boxes; the photo record's small box; the photo itself.
    static let maxPlain = 2_000_000
    static let maxPhotoBoxPlain = 32_000
    static let maxPhotoPlain = 300_000

    static func seal(_ plaintext: Data, key: SymmetricKey, context: BoxContext, bucket: Int = bucket, max: Int = maxSealed,
                     maxPlain: Int = maxPlain) throws -> Data {
        guard plaintext.count <= maxPlain else { throw StreakCryptoError.tooLarge }
        let packed = try pad(compress(plaintext), bucket: bucket)
        let sealed = try ChaChaPoly.seal(packed, using: key, authenticating: context.aad).combined
        guard sealed.count <= max else { throw StreakCryptoError.tooLarge }
        return sealed
    }

    static func open(_ sealed: Data, key: SymmetricKey, context: BoxContext, bucket: Int = bucket, max: Int = maxSealed,
                     maxPlain: Int = maxPlain) throws -> Data {
        guard sealed.count <= max else { throw StreakCryptoError.tooLarge }
        let box = try ChaChaPoly.SealedBox(combined: sealed)
        let packed = try ChaChaPoly.open(box, using: key, authenticating: context.aad)
        return try decompress(unpad(packed, bucket: bucket), maxPlain: maxPlain)
    }

    /// 4-byte big-endian length, the data, zeros up to a multiple of `bucket`.
    static func pad(_ data: Data, bucket: Int = bucket) throws -> Data {
        guard data.count < Int(UInt32.max) else { throw StreakCryptoError.tooLarge }
        var out = Data()
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(data)
        let total = ((out.count + bucket - 1) / bucket) * bucket
        out.append(Data(count: total - out.count))
        return out
    }

    static func unpad(_ data: Data, bucket: Int = bucket) throws -> Data {
        guard data.count >= 4, data.count % bucket == 0 else { throw StreakCryptoError.badPadding }
        let n = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard n <= data.count - 4 else { throw StreakCryptoError.badPadding }
        let body = data.dropFirst(4)
        guard body.dropFirst(n).allSatisfy({ $0 == 0 }) else { throw StreakCryptoError.badPadding }
        return Data(body.prefix(n))
    }

    /// 4-byte big-endian plain length, then raw deflate (the same stream `NSData.compressed(using: .zlib)` makes).
    static func compress(_ data: Data) throws -> Data {
        var out = Data()
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(try (data as NSData).compressed(using: .zlib) as Data)
        return out
    }

    /// Refuses a declared size over `maxPlain` before inflating, then inflates into a buffer of exactly that size.
    static func decompress(_ data: Data, maxPlain: Int = maxPlain) throws -> Data {
        guard data.count >= 4 else { throw StreakCryptoError.badPadding }
        let n = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard n <= maxPlain else { throw StreakCryptoError.tooLarge }
        if n == 0 { return Data() }
        let src = data.dropFirst(4)
        var out = Data(count: n + 1)                       // one spare byte: a stream longer than declared is caught
        let written = out.withUnsafeMutableBytes { dst in
            src.withUnsafeBytes { s in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, n + 1,
                                          s.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == n else { throw StreakCryptoError.badPadding }
        return out.prefix(n)
    }
}

/// A person's keys for one streak: a signing key (the owner signs hubs) and a key-agreement key (receives the
/// streak key and join requests). Kept in iCloud Keychain (KeyStore).
struct StreakIdentity {
    let signing: Curve25519.Signing.PrivateKey
    let agreement: Curve25519.KeyAgreement.PrivateKey

    static func random() -> StreakIdentity {
        StreakIdentity(signing: .init(), agreement: .init())
    }

    var signingPublic: Data { signing.publicKey.rawRepresentation }
    var agreementPublic: Data { agreement.publicKey.rawRepresentation }

    /// 64 bytes: signing private key + agreement private key, for the Keychain.
    var stored: Data { signing.rawRepresentation + agreement.rawRepresentation }

    init(signing: Curve25519.Signing.PrivateKey, agreement: Curve25519.KeyAgreement.PrivateKey) {
        self.signing = signing; self.agreement = agreement
    }

    init(stored: Data) throws {
        guard stored.count == 64 else { throw StreakCryptoError.badKey }
        signing = try .init(rawRepresentation: stored.prefix(32))
        agreement = try .init(rawRepresentation: stored.suffix(32))
    }
}

/// Seals data so only the holder of one key-agreement private key can open it: ephemeral X25519 + HKDF + ChaChaPoly.
/// Used for join requests (to the owner) and for wrapping the streak key (to a member). Output: 32-byte ephemeral
/// public key + ChaChaPoly combined box.
enum SealedToKey {
    static func seal(_ plaintext: Data, to recipient: Data, purpose: String) throws -> Data {
        let them = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: recipient)
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let key = try sharedKey(ephemeral.sharedSecretFromKeyAgreement(with: them), ephemeral.publicKey.rawRepresentation,
                                recipient, purpose)
        let box = try ChaChaPoly.seal(plaintext, using: key, authenticating: Data(purpose.utf8)).combined
        return ephemeral.publicKey.rawRepresentation + box
    }

    static func open(_ sealed: Data, with me: Curve25519.KeyAgreement.PrivateKey, purpose: String) throws -> Data {
        guard sealed.count > 32 else { throw StreakCryptoError.badEnvelope }
        let ephemeralPublic = sealed.prefix(32)
        let them = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeralPublic)
        let secret = try me.sharedSecretFromKeyAgreement(with: them)
        // A low-order or all-zero ephemeral key gives an all-zero secret: refuse it (code review test gap 10).
        guard !secret.withUnsafeBytes({ $0.allSatisfy { $0 == 0 } }) else { throw StreakCryptoError.badKey }
        let key = try sharedKey(secret, Data(ephemeralPublic), me.publicKey.rawRepresentation, purpose)
        return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: sealed.dropFirst(32)), using: key,
                                   authenticating: Data(purpose.utf8))
    }

    private static func sharedKey(_ secret: SharedSecret, _ ephemeral: Data, _ recipient: Data, _ purpose: String) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: ephemeral + recipient,
                                       sharedInfo: Data("fs-sealed-to-key-v2|\(purpose)".utf8), outputByteCount: 32)
    }

    /// The streak key wrapped for one member (the hub carries one per approved member). Bound to the streak (code
    /// review #21); the generation is inside, and the signed hub or invite around it pins where it belongs.
    static func wrap(_ key: StreakKey, for member: Data, streak: UUID) throws -> Data {
        var g = UInt32(key.generation).bigEndian
        return try seal(key.raw + Data(bytes: &g, count: 4), to: member, purpose: "wrap|\(streak.uuidString.lowercased())")
    }

    static func unwrap(_ wrapped: Data, with me: Curve25519.KeyAgreement.PrivateKey, streak: UUID) throws -> StreakKey {
        let plain = try open(wrapped, with: me, purpose: "wrap|\(streak.uuidString.lowercased())")
        guard plain.count == 36 else { throw StreakCryptoError.badKey }
        return StreakKey(raw: plain.prefix(32), generation: plain.suffix(4).reduce(0) { $0 << 8 | Int($1) })
    }
}

/// A signed record body: the owner's hub and the owner's invite record (V2.1). Readers accept only a valid signature by
/// the expected key, and pick the highest epoch.
struct SignedEnvelope: Codable, Equatable {
    var format = 2
    var generation: Int
    var epoch: Int
    var signer: Data          // 32-byte Curve25519 signing public key
    var sealed: Data          // a Box
    var signature: Data

    static func message(tag: String, generation: Int, epoch: Int, sealed: Data) -> Data {
        Data("fs-signed-v2|\(tag)|\(generation)|\(epoch)|".utf8) + sealed
    }

    static func sign(sealed: Data, tag: String, generation: Int, epoch: Int, by identity: StreakIdentity) throws -> SignedEnvelope {
        let sig = try identity.signing.signature(for: message(tag: tag, generation: generation, epoch: epoch, sealed: sealed))
        return SignedEnvelope(generation: generation, epoch: epoch, signer: identity.signingPublic, sealed: sealed, signature: sig)
    }

    /// True only when the signature is valid and made by `expectedSigner`.
    func isValid(tag: String, expectedSigner: Data) -> Bool {
        guard format == 2, signer == expectedSigner,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: signer) else { return false }
        return key.isValidSignature(signature, for: Self.message(tag: tag, generation: generation, epoch: epoch, sealed: sealed))
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }

    static func decode(_ data: Data) throws -> SignedEnvelope {
        guard let e = try? JSONDecoder().decode(SignedEnvelope.self, from: data) else { throw StreakCryptoError.badEnvelope }
        return e
    }
}
