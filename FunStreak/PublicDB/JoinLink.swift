import Foundation

/// The invite link (plan V2.1, V2.5). It carries the invite secret `Kj` and the owner's signing public key, never the
/// streak key. Everything secret is in the fragment, which browsers and web servers never send.
///   https://christinezh0u.github.io/j#v1.<b64url Kj>.<b64url owner signing key>
///   funstreak://join#v1.<…>.<…>         (fallback, also what the web page's button opens)
/// shortcut: the universal-link domain needs the user-site repo and an AASA file (D2, not published yet).
struct JoinLink: Equatable {
    static let webHost = "christinezh0u.github.io"
    static let webPath = "/j"
    static let scheme = "funstreak"

    var secret: InviteSecret
    var ownerSigningKey: Data

    var fragment: String { "v1.\(Self.b64url(secret.raw)).\(Self.b64url(ownerSigningKey))" }
    var webURL: URL { URL(string: "https://\(Self.webHost)\(Self.webPath)#\(fragment)")! }
    var appURL: URL { URL(string: "\(Self.scheme)://join#\(fragment)")! }

    /// Accepts the web link (with `/j` or `/j/`) and the app link; anything else is nil.
    static func parse(_ url: URL) -> JoinLink? {
        let isWeb = url.scheme == "https" && url.host?.lowercased() == webHost && (url.path == webPath || url.path == webPath + "/")
        let isApp = url.scheme == scheme && url.host == "join" && (url.path.isEmpty || url.path == "/")
        guard isWeb || isApp, let fragment = url.fragment else { return nil }
        let parts = fragment.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "v1",
              let secret = b64urlDecode(String(parts[1])), secret.count == 32,
              let owner = b64urlDecode(String(parts[2])), owner.count == 32 else { return nil }
        return JoinLink(secret: InviteSecret(raw: secret), ownerSigningKey: owner)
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
