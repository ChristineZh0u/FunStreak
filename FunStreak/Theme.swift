import SwiftUI

/// The campfire look in one place. Colors wrap the asset catalog (each has a dark variant).
enum Theme {
    /// Asset names behind the tokens. A unit test checks every one exists with a dark variant.
    static let colorAssetNames = [
        "PageBackground", "Cream", "CreamRow", "DoneRow", "WarmBrown", "WarmSecondary",
        "WarmGreen", "WarmGreenText", "FlameOrange", "Danger",
    ]

    static let page = Color("PageBackground")
    static let card = Color("Cream")
    static let row = Color("CreamRow")
    static let done = Color("DoneRow")
    static let text = Color("WarmBrown")
    static let textSecondary = Color("WarmSecondary")
    static let graphic = Color("WarmGreen")
    static let accent = Color("WarmGreenText")
    static let good = Color("WarmGreenText")
    static let warn = Color("FlameOrange")
    static let danger = Color("Danger")

    enum Radius {
        static let chip: CGFloat = 10
        static let card: CGFloat = 18
        static let sheet: CGFloat = 28
        static let all: Set<CGFloat> = [chip, card, sheet]
    }

    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Font {
        static let title = SwiftUI.Font.title2.bold()
        static let headline = SwiftUI.Font.headline
        static let body = SwiftUI.Font.callout
        static let caption = SwiftUI.Font.subheadline.weight(.medium)
        static let number = SwiftUI.Font.system(.largeTitle, design: .rounded).weight(.bold)
    }
}
