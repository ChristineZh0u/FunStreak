import Foundation

/// The invite link (plan V2.1, D2). It carries the invite secret `Kj` and the owner's signing public key, never the
/// streak key. Everything secret is in the fragment.
///   funstreak://join#v1.<b64url Kj>.<b64url owner signing key>      (the only link the app sends, D2)
/// The `v1.` fragment is versioned and the parser already accepts an https form, so a universal link can be added
/// later without changing old links. shortcut: no web page/AASA (D2: funstreak:// only); copy/paste covers chat apps
/// that do not make the link tappable.
struct JoinLink: Equatable {
    static let webHost = "christinezh0u.github.io"
    static let webPath = "/j"
    static let scheme = "funstreak"

    var secret: InviteSecret
    var ownerSigningKey: Data

    var fragment: String { "v1.\(Self.b64url(secret.raw)).\(Self.b64url(ownerSigningKey))" }
    /// The link the app sends and copies.
    var url: URL { appURL }
    var appURL: URL { URL(string: "\(Self.scheme)://join#\(fragment)")! }
    /// Not sent today (D2); kept so a universal link can be turned on later.
    var webURL: URL { URL(string: "https://\(Self.webHost)\(Self.webPath)#\(fragment)")! }

    /// Pasted text: the first link in it (people paste the whole message), trimmed.
    static func parse(text: String) -> JoinLink? {
        for word in text.split(whereSeparator: { $0.isWhitespace || $0 == "\"" || $0 == "“" || $0 == "”" }) {
            if let url = URL(string: String(word).trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "_-")))),
               let link = parse(url) { return link }
        }
        return nil
    }

    /// Accepts the app link and the (future) web link with `/j` or `/j/`; anything else is nil.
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
