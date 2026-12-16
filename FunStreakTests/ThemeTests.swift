import XCTest
import UIKit
@testable import FunStreak

final class ThemeTests: XCTestCase {
    private func rgba(_ name: String, _ style: UIUserInterfaceStyle) -> [CGFloat]? {
        let traits = UITraitCollection(userInterfaceStyle: style)
        guard let c = UIColor(named: name, in: Bundle(for: AppModel.self), compatibleWith: traits) else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b, a]
    }

    func testEveryThemeColorExistsWithDarkVariant() {
        for name in Theme.colorAssetNames {
            let light = rgba(name, .light), dark = rgba(name, .dark)
            XCTAssertNotNil(light, name)
            XCTAssertNotNil(dark, name)
            XCTAssertNotEqual(light, dark, "\(name) has no distinct dark variant")
        }
    }

    func testRadiusSetIsExactlyThree() {
        XCTAssertEqual(Theme.Radius.all, [10, 18, 28])
    }
}
