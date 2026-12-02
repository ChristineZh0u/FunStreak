import XCTest

/// Fails if any String Catalog key has no translated zh-Hans value.
final class LocalizationTests: XCTestCase {
    private func catalog(_ name: String) throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("FunStreak/\(name).xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(json?["strings"] as? [String: Any])
    }

    /// True when the localization has a translated value (plain, or every plural/device variant).
    private func isTranslated(_ loc: [String: Any]?) -> Bool {
        guard let loc else { return false }
        if let unit = loc["stringUnit"] as? [String: Any] {
            return unit["state"] as? String == "translated" && !(unit["value"] as? String ?? "").isEmpty
        }
        if let variations = loc["variations"] as? [String: [String: [String: Any]]] {
            let all = variations.values.flatMap { $0.values }
            return !all.isEmpty && all.allSatisfy { isTranslated($0) }
        }
        return false
    }

    func testEveryKeyHasChinese() throws {
        for name in ["Localizable", "InfoPlist"] {
            let strings = try catalog(name)
            XCTAssertFalse(strings.isEmpty, name)
            for (key, value) in strings {
                let locs = (value as? [String: Any])?["localizations"] as? [String: [String: Any]]
                XCTAssertTrue(isTranslated(locs?["zh-Hans"]), "\(name): '\(key)' lacks zh-Hans")
            }
        }
    }

    /// Every `tr("...")` in the app's sources must have a key in the catalog (interpolations count as %@ or %lld).
    func testEveryTrLiteralIsInTheCatalog() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FunStreak")
        let keys = Set(try catalog("Localizable").keys)
        let regex = try NSRegularExpression(pattern: #"tr\("((?:[^"\\]|\\.)*)"\)"#)
        var missing: [String] = []
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                var key = String(text[Range(m.range(at: 1), in: text)!])
                // Interpolations (one level of nested parentheses) become placeholders.
                key = key.replacingOccurrences(of: #"\\\((?:[^()]|\([^()]*\))*\)"#, with: "\u{1}", options: .regularExpression)
                key = key.replacingOccurrences(of: "\\\"", with: "\"")
                var n = 0
                var positional = ""
                for ch in key { if ch == "\u{1}" { n += 1; positional += "%\(n)$@" } else { positional.append(ch) } }
                let candidates = [key.replacingOccurrences(of: "\u{1}", with: "%@"), key.replacingOccurrences(of: "\u{1}", with: "%lld"), positional]
                if keys.isDisjoint(with: candidates) { missing.append("\(file.lastPathComponent): \(key)") }
            }
        }
        XCTAssertTrue(missing.isEmpty, "missing from Localizable.xcstrings: \(missing)")
    }

    func testPluralKeysHaveEnglishOneAndOther() throws {
        let strings = try catalog("Localizable")
        let key = try XCTUnwrap(strings["%lld people"] as? [String: Any])
        let en = ((key["localizations"] as? [String: Any])?["en"] as? [String: Any])?["variations"] as? [String: Any]
        let plural = try XCTUnwrap(en?["plural"] as? [String: Any])
        XCTAssertNotNil(plural["one"])
        XCTAssertNotNil(plural["other"])
    }
}
