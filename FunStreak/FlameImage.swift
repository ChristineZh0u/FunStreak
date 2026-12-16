import SwiftUI

/// The flame look for a state. Backed by the user-provided sprites, with the 🔥 emoji as a fallback if an image
/// fails to load.
enum FlameState: Equatable {
    case normal     // a live streak
    case atRisk     // due, incomplete, after the risk hour
    case done       // completed today
    case ice        // a saved day / excused day / planned break, and the streak-save slots

    var asset: String {
        switch self {
        case .normal: "flame-normal"
        case .atRisk: "flame-at-risk"
        case .done:   "flame-done"
        case .ice:    "flame-ice"
        }
    }
}

/// Renders a flame sprite at a point size, falling back to the 🔥 emoji when the asset is missing.
struct FlameImage: View {
    let state: FlameState
    var size: CGFloat = 22

    var body: some View {
        if let ui = UIImage(named: state.asset) {
            Image(uiImage: ui).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Text(verbatim: state == .ice ? "🧊" : "🔥").font(.system(size: size * 0.9))
                .frame(width: size, height: size)
        }
    }
}
