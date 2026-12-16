import SwiftUI

/// The Today hero background: a pixel-art lake scene for the time of day, with the animated campfire sitting in its stone pit.
/// Five scenes (morning 5-9, day 9-17, evening 17-20, night 20-5 with a warm or a cold pit), the same in light and dark mode.
/// The fire is a sprite loop: living (a check-in today), magic (a milestone day), dying once (a check-in taken back or a
/// streak lost) and then smouldering embers (nothing checked in yet), or an empty pit for someone who never had a streak.
enum FireMode: Equatable {
    case empty, live, magic, smolder
    case dying(Date)
}

/// Remembers which milestones already got their toast, so undo, redo or a backfilled day never repeats it.
enum MagicCelebrations {
    private static let key = "magicCelebrated"
    /// True once per (habit, unit, number), ever; marks it as celebrated.
    static func claim(habit: UUID?, unit: String, value: Int, defaults: UserDefaults = .standard) -> Bool {
        let id = "\(habit?.uuidString ?? "-")|\(unit)|\(value)"
        var seen = Set(defaults.stringArray(forKey: key) ?? [])
        guard !seen.contains(id) else { return false }
        seen.insert(id)
        defaults.set(Array(seen), forKey: key)
        return true
    }
}

/// 7, 30, 100, 365 and every further 365 days (or weeks, months, years: the number is what counts).
func isMagicMilestone(_ n: Int) -> Bool { n == 7 || n == 30 || n == 100 || (n >= 365 && n % 365 == 0) }

struct HeroScene: View {
    let hour: Int
    /// Everything due today is done (picks the warm night scene).
    let allDone: Bool
    /// At least one check-in today: the fire is lit.
    let lit: Bool
    /// Someone who never had a streak sees an empty pit.
    let hasHero: Bool
    /// The hero habit (a milestone toast is shown once per habit and number).
    var habitID: UUID? = nil
    /// The hero streak: its number, unit, and whether its habit is done today.
    let value: Int
    let unit: TodayViewModel.Unit
    let heroDone: Bool
    let reduceMotion: Bool
    /// A phone-check violation not shown yet: the fire dies once now (when the pit has nothing else lit), then it is marked shown.
    var dyingToken: String? = nil
    var onDying: () -> Void = {}

    @Environment(\.scenePhase) private var phase
    @State private var mode: FireMode = .empty
    @State private var ready = false
    @State private var toast: String?
    @State private var burst = 0
    @State private var toastTask: Task<Void, Never>?
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var onScreen = true

    private var target: FireMode { Self.fireMode(hasHero: hasHero, lit: lit, heroDone: heroDone, value: value) }

    /// Which fire the pit shows. A streak with a check-in today is never a dead or empty fire.
    static func fireMode(hasHero: Bool, lit: Bool, heroDone: Bool, value: Int) -> FireMode {
        guard hasHero else { return .empty }
        guard lit else { return .smolder }
        return heroDone && isMagicMilestone(value) ? .magic : .live
    }

    private var background: String {
        switch hour {
        case 5..<9: "hero-morning"
        case 9..<17: "hero-day"
        case 17..<20: "hero-evening"
        default: allDone ? "hero-nightlit" : "hero-nightcold"
        }
    }

    // The pit in the artwork (fractions of the picture), and how wide the logs should look against the stones.
    private let pitX: CGFloat = 0.242, pitY: CGFloat = 0.84, logsWidth: CGFloat = 0.20

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let s = max(w / 1448, h / 1086)                     // fill; the picture is 4:3
            let iw = 1448 * s, ih = 1086 * s
            // Keep the pit in view: its x at about 30% of the width, its y a little above the cream sheet.
            let ox = min(0, max(w - iw, 0.30 * w - pitX * iw))
            let oy = min(0, max(h - ih, 0.74 * h - pitY * ih))
            let fs = logsWidth * iw / FireSprites.logsWidth                  // points per sprite pixel
            ZStack(alignment: .topLeading) {
                Image(background).resizable().interpolation(.none).frame(width: iw, height: ih).offset(x: ox, y: oy)
                    .id(background)
                    .transition(.opacity)
                fire(scale: fs)
                    .frame(width: FireSprites.size.width * fs, height: FireSprites.size.height * fs)
                    .position(x: pitX * iw + ox, y: pitY * ih + oy - FireSprites.size.height * fs / 2 + 3 * fs)
                if burst > 0 && !reduceMotion { SparkleBurst().id(burst).position(x: pitX * iw + ox, y: pitY * ih + oy - 60 * fs) }
                // Soft scrims keep the greeting, the number and the buttons readable on any scene.
                LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.45))
                LinearGradient(colors: [.clear, .black.opacity(0.25)], startPoint: .init(x: 0.5, y: 0.6), endPoint: .bottom)
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: background)
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(verbatim: toast).font(.subheadline.weight(.bold)).foregroundStyle(Color("WarmBrown"))
                        .padding(.horizontal, 14).padding(.vertical, 8).background(Capsule().fill(Color("Cream")))
                        .padding(.bottom, 44).transition(.opacity.combined(with: .move(edge: .bottom)))
                        .accessibilityIdentifier("hero-toast")
                }
            }
        }
        .accessibilityHidden(true)
        .onAppear { mode = target; ready = true; fireDies() }
        .onChange(of: dyingToken) { _, _ in fireDies() }
        .onChange(of: target) { old, new in settle(from: old, to: new) }
        .onChange(of: value) { old, new in
            // A lost streak (the number fell) plays the dying fire once, even when the pit was already smouldering.
            if new < old, hasHero, case .smolder = mode { startDying() }
            if new > old, isMagicMilestone(new), heroDone, lit,
               MagicCelebrations.claim(habit: habitID, unit: "\(unit)", value: new) {
                // "tonight" only from 17:00; earlier in the day it says "today".
                let phrase = streakPhrase(new, unit)
                let text = hour >= 17 || hour < 5 ? tr("\(phrase)! Magic fire tonight.") : tr("\(phrase)! Magic fire today.")
                if !reduceMotion { withAnimation(.easeOut(duration: 0.3)) { toast = text }; burst += 1 } else { toast = text }
                UIAccessibility.post(notification: .announcement, argument: text)
                toastTask?.cancel()
                toastTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3.2))
                    if !Task.isCancelled { withAnimation { toast = nil } }
                }
            }
        }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onChange(of: phase) { _, p in if p == .active { onScreen = true } }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    /// Plays the dying fire once for a new violation, then marks it shown so it never repeats. Nothing to kill (no streak, or
    /// another habit keeps the pit lit): it is only marked shown.
    private func fireDies() {
        guard dyingToken != nil else { return }
        if hasHero, target == .smolder { startDying() }
        onDying()
    }

    private func settle(from old: FireMode, to new: FireMode) {
        switch (old, new) {
        case (.live, .smolder), (.magic, .smolder): startDying()           // a check-in taken back
        default: withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { mode = new }
        }
    }

    private func startDying() {
        if case .dying = mode { return }                                   // already playing: never restart it
        guard !reduceMotion else { mode = .smolder; return }
        mode = .dying(Date())
        DispatchQueue.main.asyncAfter(deadline: .now() + FireSprites.dyingSeconds + 0.1) {
            if case .dying = mode { withAnimation(.easeInOut(duration: 0.4)) { mode = target == .smolder ? .smolder : target } }
        }
    }

    @ViewBuilder private func fire(scale: CGFloat) -> some View {
        let play = FirePlayback.decide(reduceMotion: reduceMotion, lowPower: lowPower, appActive: phase == .active, onScreen: onScreen)
        let paused = play == .paused || play == .still
        let still = play == .still
        switch mode {
        case .empty: Color.clear
        case .live:
            FireLoop(set: "live", frames: Array(0..<16), fps: play.fps(normal: 9), still: 5, paused: paused, reduceMotion: still).transition(.opacity)
        case .magic:
            FireLoop(set: "magic", frames: Array(0..<16), fps: play.fps(normal: 9), still: 5, paused: paused, reduceMotion: still).transition(.opacity)
        case .smolder:
            FireLoop(set: "dying", frames: [12, 13, 14, 15, 14, 13], fps: play.fps(normal: 2.5), still: 15, paused: paused, reduceMotion: still).transition(.opacity)
        case .dying where still:
            FireFrame(name: FireSprites.name("dying", 15))
        case .dying(let start):
            FireOnce(set: "dying", start: start, paused: paused).transition(.opacity)
        }
    }
}

enum FireSprites {
    /// The slices are 180 x 234 sprite pixels with the logs' bottom centre at the foot; the logs are about 150 pixels wide.
    static let size = CGSize(width: 180, height: 234)
    static let logsWidth: CGFloat = 150
    static let dyingSeconds = 1.6
    static func name(_ set: String, _ i: Int) -> String { String(format: "fire-%@-%02d", set, i) }
}

private struct FireFrame: View {
    let name: String
    var body: some View { Image(name).resizable().interpolation(.none).aspectRatio(contentMode: .fit) }
}

/// A looping fire. Reduce Motion or an inactive app shows one still frame.
private struct FireLoop: View {
    let set: String, frames: [Int], fps: Double, still: Int, paused: Bool, reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            FireFrame(name: FireSprites.name(set, still))
        } else {
            TimelineView(.animation(minimumInterval: 1 / fps, paused: paused)) { ctx in
                let i = Int(ctx.date.timeIntervalSinceReferenceDate * fps) % frames.count
                FireFrame(name: FireSprites.name(set, frames[i]))
            }
        }
    }
}

/// The dying fire, once, from the first to the last frame, then it holds the last frame.
private struct FireOnce: View {
    let set: String, start: Date, paused: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 12, paused: paused)) { ctx in
            let p = max(0, min(1, ctx.date.timeIntervalSince(start) / FireSprites.dyingSeconds))
            FireFrame(name: FireSprites.name(set, min(15, Int(p * 16))))
        }
    }
}

/// A short burst of coloured pixel sparkles when a milestone is reached.
struct SparkleBurst: View {
    @State private var out = false
    private let colors: [Color] = [.pink, .yellow, .cyan, .orange, .purple, .mint]

    var body: some View {
        ZStack {
            ForEach(0..<18, id: \.self) { i in
                let angle = Double(i) / 18 * 2 * .pi
                let radius: CGFloat = 50 + CGFloat((i * 37) % 40)
                Rectangle().fill(colors[i % colors.count]).frame(width: 6, height: 6)
                    .offset(x: out ? cos(angle) * radius : 0, y: out ? sin(angle) * radius - 10 : 0)
                    .opacity(out ? 0 : 1)
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 1.1)) { out = true } }
    }
}
