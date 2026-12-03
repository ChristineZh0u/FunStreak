import SwiftUI

/// The Today header: a chunky-pixel sunset (or night) scene drawn in code. Sky, clouds, stepped mountains, pines, grass
/// and sparkles. Sparkles twinkle and clouds drift; the animation pauses while the view is off screen or the app is in
/// the background, and stays still under Reduce Motion.
/// shortcut: everything is drawn with rectangles on a 4 pt grid; swap layers for pixel-art images when they exist
/// (see the art list in docs/SHARING_PLAN.md §20).
struct CampfireScene: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    let hour: Int

    var body: some View {
        let palette = ScenePalette.for(hour: hour, dark: scheme == .dark)
        let paused = reduceMotion || !visible || phase != .active
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: paused)) { context in
            let t = paused ? 0 : context.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: true) { ctx, size in
                SceneDrawing(palette: palette, t: t).draw(in: &ctx, size: size)
            }
        }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .accessibilityHidden(true)
    }
}

/// Colours for one time of day. Dark mode always uses the night sky.
struct ScenePalette {
    var skyTop: Color, skyBottom: Color, glow: Color
    var cloud: Color, cloudShade: Color
    var farMountain: Color, nearMountain: Color
    var pine: Color, pineDark: Color, grass: Color, grassLight: Color
    var stars: Bool

    static func `for`(hour: Int, dark: Bool) -> ScenePalette {
        if dark || hour < 5 || hour >= 21 { return night }
        if hour < 11 { return morning }
        if hour < 17 { return day }
        return dusk
    }

    private static func c(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    static let morning = ScenePalette(skyTop: c(0x9A86C8), skyBottom: c(0xF6B98A), glow: c(0xFFE2A8),
                                      cloud: c(0xF7C1A0), cloudShade: c(0xE59A8A),
                                      farMountain: c(0x9C82B8), nearMountain: c(0x6E5A8E),
                                      pine: c(0x3F6B45), pineDark: c(0x2C4E35), grass: c(0x6E9A45), grassLight: c(0x9CBF5A), stars: false)
    static let day = ScenePalette(skyTop: c(0x8FA8DA), skyBottom: c(0xF3C79A), glow: c(0xFFF0C2),
                                  cloud: c(0xFBE3CF), cloudShade: c(0xE9BBA6),
                                  farMountain: c(0x9A92C2), nearMountain: c(0x6C6496),
                                  pine: c(0x3F6B45), pineDark: c(0x2C4E35), grass: c(0x73A04A), grassLight: c(0xA3C65E), stars: false)
    static let dusk = ScenePalette(skyTop: c(0x7E6AB4), skyBottom: c(0xF2A07A), glow: c(0xFFC98A),
                                   cloud: c(0xF0A58C), cloudShade: c(0xD27E7C),
                                   farMountain: c(0x8A6FA8), nearMountain: c(0x5E4A7E),
                                   pine: c(0x355E40), pineDark: c(0x243F2E), grass: c(0x5F8A3F), grassLight: c(0x8CAF50), stars: false)
    static let night = ScenePalette(skyTop: c(0x14163A), skyBottom: c(0x4B3A6E), glow: c(0x7A5C9A),
                                    cloud: c(0x4A4470), cloudShade: c(0x3A3560),
                                    farMountain: c(0x3A3263), nearMountain: c(0x272247),
                                    pine: c(0x1E3A2E), pineDark: c(0x142A21), grass: c(0x2E4A2C), grassLight: c(0x3F6338), stars: true)
}

/// The drawing itself, kept apart from the view so it has no state.
private struct SceneDrawing {
    let palette: ScenePalette
    let t: TimeInterval
    let px: CGFloat = 4

    func draw(in ctx: inout GraphicsContext, size: CGSize) {
        let w = size.width, h = size.height
        ctx.fill(Path(CGRect(origin: .zero, size: size)),
                 with: .linearGradient(Gradient(colors: [palette.skyTop, palette.skyBottom]),
                                       startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.8)))
        // Low sun glow behind the mountains.
        ctx.fill(Path(ellipseIn: CGRect(x: w * 0.3, y: h * 0.38, width: w * 0.5, height: h * 0.35)),
                 with: .radialGradient(Gradient(colors: [palette.glow.opacity(0.7), palette.glow.opacity(0)]),
                                       center: CGPoint(x: w * 0.55, y: h * 0.56), startRadius: 0, endRadius: w * 0.3))
        if palette.stars { stars(&ctx, w: w, h: h) }
        clouds(&ctx, w: w, h: h)
        mountains(&ctx, w: w, h: h, base: h * 0.70, peak: h * 0.40, seed: 1.3, color: palette.farMountain)
        mountains(&ctx, w: w, h: h, base: h * 0.76, peak: h * 0.52, seed: 4.1, color: palette.nearMountain)
        pines(&ctx, w: w, h: h)
        grass(&ctx, w: w, h: h)
        sparkles(&ctx, w: w, h: h)
    }

    private func cell(_ ctx: inout GraphicsContext, _ x: CGFloat, _ y: CGFloat, _ cw: CGFloat, _ ch: CGFloat, _ color: Color) {
        let snap = { (v: CGFloat) in (v / px).rounded(.down) * px }
        ctx.fill(Path(CGRect(x: snap(x), y: snap(y), width: max(px, snap(cw)), height: max(px, snap(ch)))), with: .color(color))
    }

    private func stars(_ ctx: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        for i in 0..<28 {
            let x = CGFloat((i * 73) % 97) / 97 * w
            let y = CGFloat((i * 41) % 53) / 53 * h * 0.45
            let a = 0.5 + 0.5 * sin(t * 1.7 + Double(i))
            cell(&ctx, x, y, px, px, .white.opacity(0.35 + 0.5 * a))
        }
    }

    private func clouds(_ ctx: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        let specs: [(x: CGFloat, y: CGFloat, s: CGFloat, speed: Double)] = [(0.08, 0.18, 1.0, 3), (0.62, 0.12, 1.3, 2), (0.35, 0.30, 0.8, 4), (0.85, 0.34, 0.9, 2.5)]
        for c in specs {
            let span = w + 160
            let x = (c.x * w + CGFloat(t * c.speed)).truncatingRemainder(dividingBy: span) - 80
            let y = c.y * h, u = 8 * c.s
            cell(&ctx, x, y + u, u * 9, u * 1.5, palette.cloud)
            cell(&ctx, x + u * 2, y, u * 5, u * 1.5, palette.cloud)
            cell(&ctx, x + u, y + u * 2.2, u * 8, u, palette.cloudShade)
        }
    }

    /// A stepped ridge: heights from a few sines, snapped to the pixel grid in chunky columns.
    private func mountains(_ ctx: inout GraphicsContext, w: CGFloat, h: CGFloat, base: CGFloat, peak: CGFloat, seed: Double, color: Color) {
        let col = px * 3
        var x: CGFloat = 0
        while x < w {
            let u = Double(x / w)
            let n = 0.5 + 0.28 * sin(u * 7 + seed) + 0.17 * sin(u * 17 + seed * 2) + 0.05 * sin(u * 37)
            let top = base - CGFloat(max(0, min(1, n))) * (base - peak)
            cell(&ctx, x, top, col, h - top, color)
            x += col
        }
    }

    private func pines(_ ctx: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        let spots: [(CGFloat, CGFloat)] = [(0.02, 1.2), (0.09, 0.9), (0.16, 0.7), (0.80, 0.75), (0.88, 1.0), (0.96, 1.25)]
        for (fx, s) in spots {
            let cx = fx * w, ground = h * 0.86, tall = 110 * s
            let tiers = 7
            for i in 0..<tiers {
                let f = CGFloat(i) / CGFloat(tiers)
                let width = (10 + 34 * f) * s
                let y = ground - tall + tall * f * 0.92
                cell(&ctx, cx - width / 2, y, width, tall / CGFloat(tiers) + px, i % 2 == 0 ? palette.pine : palette.pineDark)
            }
            cell(&ctx, cx - 4, ground - 8, 8, 12, palette.pineDark)
        }
    }

    private func grass(_ ctx: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        let top = h * 0.84
        cell(&ctx, 0, top, w, h - top, palette.grass)
        var x: CGFloat = 0, i = 0
        while x < w {
            let tuft = CGFloat((i * 7) % 3 + 1) * px
            cell(&ctx, x, top - tuft, px, tuft, palette.grassLight)
            x += px * CGFloat((i * 5) % 4 + 2)
            i += 1
        }
    }

    private func sparkles(_ ctx: inout GraphicsContext, w: CGFloat, h: CGFloat) {
        let spots: [(CGFloat, CGFloat)] = [(0.22, 0.30), (0.40, 0.22), (0.30, 0.52), (0.58, 0.88), (0.46, 0.46), (0.72, 0.60)]
        for (i, s) in spots.enumerated() {
            let a = 0.55 + 0.45 * sin(t * 2.2 + Double(i) * 1.7)
            let x = s.0 * w, y = s.1 * h
            let col = Color(red: 1, green: 0.92, blue: 0.6).opacity(a)
            cell(&ctx, x, y - px * 2, px, px * 5, col)
            cell(&ctx, x - px * 2, y, px * 5, px, col)
        }
    }
}

/// A ring of chunky stones under the campfire, drawn on the same 4 pt grid.
struct StoneRing: View {
    var body: some View {
        Canvas { ctx, size in
            let px: CGFloat = 4
            let stones = 6
            let sw = size.width / CGFloat(stones)
            for i in 0..<stones {
                let x = CGFloat(i) * sw
                let rise: CGFloat = (i == 0 || i == stones - 1) ? 6 : 0
                let r = CGRect(x: x + px / 2, y: size.height * 0.25 + rise, width: sw - px, height: size.height * 0.75 - rise)
                ctx.fill(Path(roundedRect: r, cornerRadius: px * 2), with: .color(Color(red: 0.48, green: 0.36, blue: 0.30)))
                ctx.fill(Path(CGRect(x: r.minX + px, y: r.minY + px, width: r.width - px * 3, height: px)),
                         with: .color(Color(red: 0.66, green: 0.52, blue: 0.44)))
                ctx.fill(Path(CGRect(x: r.minX + px, y: r.maxY - px * 2, width: r.width - px * 2, height: px)),
                         with: .color(Color(red: 0.34, green: 0.25, blue: 0.22)))
            }
        }
        .accessibilityHidden(true)
    }
}
