import Foundation

/// The invite link (plan V2.1, D2). It carries the invite secret `Kj` and the owner's signing public key, never the
/// streak key. Everything secret is in the fragment.
///   funstreak://join#v1.<b64url Kj>.<b64url owner signing key>.<b64url owner iCloud ID>   (the only link sent, D2)
/// The `v1.` fragment is versioned and the parser already accepts an https form, so a universal link can be added
/// later without changing old links. shortcut: no web page/AASA (D2: funstreak:// only); copy/paste covers chat apps
/// that do not make the link tappable.
struct JoinLink: Equatable {
    static let webHost = "christinezh0u.github.io"
    static let webPath = "/j"
    static let scheme = "funstreak"

    var secret: InviteSecret
    var ownerSigningKey: Data
    /// The owner's iCloud user record name, so the invite is found by tag + creator and a flood cannot hide it.
    /// Empty only in tests; then the invite is searched page by page.
    var ownerUserID: UserID = ""

    var fragment: String {
        "v1.\(Self.b64url(secret.raw)).\(Self.b64url(ownerSigningKey)).\(Self.b64url(Data(ownerUserID.utf8)))"
    }
    /// The link the app sends and copies.
    var url: URL { appURL }
    var appURL: URL { URL(string: "\(Self.scheme)://join#\(fragment)")! }
    /// Not sent today (D2); kept so a universal link can be turned on later.
    var webURL: URL { URL(string: "https://\(Self.webHost)\(Self.webPath)#\(fragment)")! }

    /// Pasted text: the first link in it (people paste the whole message), trimmed.
    /// Caps on pasted text and on each link part, before any decoding (code review #10).
    static let maxPastedText = 4096
    static let maxPart = 100

    static func parse(text full: String) -> JoinLink? {
        let text = String(full.prefix(maxPastedText))
        // Find each link start, wherever it is (Chinese text puts "：" right before it, with no space).
        for prefix in ["\(scheme)://", "https://"] {
            var rest = text[...]
            while let r = rest.range(of: prefix, options: .caseInsensitive) {
                let tail = rest[r.lowerBound...]
                let end = tail.firstIndex { $0.isWhitespace || "\"“”'‘’<>（）()，。！？、".contains($0) } ?? tail.endIndex
                let candidate = String(tail[..<end]).trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "_-")))
                if let url = URL(string: candidate), let link = parse(url) { return link }
                rest = rest[r.upperBound...]
            }
        }
        return nil
    }

    /// Accepts the app link and the (future) web link with `/j` or `/j/`; anything else is nil.
    static func parse(_ url: URL) -> JoinLink? {
        let isWeb = url.scheme == "https" && url.host?.lowercased() == webHost && (url.path == webPath || url.path == webPath + "/")
        let isApp = url.scheme == scheme && url.host == "join" && (url.path.isEmpty || url.path == "/")
        guard isWeb || isApp, let fragment = url.fragment else { return nil }
        guard fragment.count <= 4 * maxPart else { return nil }
        let parts = fragment.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "v1", parts.allSatisfy({ $0.count <= maxPart }),
              let secret = b64urlDecode(String(parts[1])), secret.count == 32,
              let owner = b64urlDecode(String(parts[2])), owner.count == 32,
              let userData = b64urlDecode(String(parts[3])), !userData.isEmpty, userData.count <= 128,
              let user = String(data: userData, encoding: .utf8),
              user.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return JoinLink(secret: InviteSecret(raw: secret), ownerSigningKey: owner, ownerUserID: user)
    }

    static func b64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func b64urlDecode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII || $0 == "-" || $0 == "_" }) else { return nil }
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}
