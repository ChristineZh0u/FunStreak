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

    func testPluralKeysHaveEnglishOneAndOther() throws {
        let strings = try catalog("Localizable")
        let key = try XCTUnwrap(strings["%lld people"] as? [String: Any])
        let en = ((key["localizations"] as? [String: Any])?["en"] as? [String: Any])?["variations"] as? [String: Any]
        let plural = try XCTUnwrap(en?["plural"] as? [String: Any])
        XCTAssertNotNil(plural["one"])
        XCTAssertNotNil(plural["other"])
    }
}
