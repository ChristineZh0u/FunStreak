import Foundation

/// When the hero fire moves, in one pure place so it can be tested.
///  - Reduce Motion: a still frame, always.
///  - The app is not active, or Today is not on screen: paused (nothing draws).
///  - Low Power Mode: a slow loop (3 frames a second), NOT a still picture. In build 128 a phone in Low Power Mode showed a
///    frozen fire and it read as a bug.
///  - Otherwise: the normal loop.
enum FirePlayback: Equatable {
    case still, paused, slow, normal

    /// Frames per second for a loop at its normal speed `fps`.
    func fps(normal: Double) -> Double { self == .slow ? min(3, normal) : normal }

    static func decide(reduceMotion: Bool, lowPower: Bool, appActive: Bool, onScreen: Bool) -> FirePlayback {
        if reduceMotion { return .still }
        if !appActive || !onScreen { return .paused }
        return lowPower ? .slow : .normal
    }
}
