import SwiftUI

// MARK: Logic (pure, so it can be tested)

/// One action at a time: `begin()` is true for the first caller only, until `end()`.
struct InFlightGuard {
    private(set) var running = false
    mutating func begin() -> Bool { if running { return false }; running = true; return true }
    mutating func end() { running = false }
}

/// Ignores taps that come right after an accepted one (a double tap on a check-in must not undo it).
struct TapGate {
    var window: TimeInterval = 0.6
    private var last: Date = .distantPast
    mutating func accept(at now: Date = Date()) -> Bool {
        guard now.timeIntervalSince(last) >= window else { return false }
        last = now
        return true
    }
}

/// Repeated taps are one write: the newest value wins once `delay` has passed with no new tap.
@MainActor
final class LastWinsDebouncer {
    private var task: Task<Void, Never>?
    private let delay: Duration
    init(delay: Duration = .milliseconds(500)) { self.delay = delay }
    func submit(_ action: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task { @MainActor [delay] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { action() }
        }
    }
    func cancel() { task?.cancel(); task = nil }
}

// MARK: Shared gate: a sheet's buttons wait for each other

/// A sheet or screen can put `.actionGate()` on its root: while one `AsyncButton` inside it runs, its siblings are disabled.
final class ActionGate: ObservableObject {
    @Published private(set) var running = 0
    func enter() { running += 1 }
    func leave() { running = max(0, running - 1) }
    var busy: Bool { running > 0 }
}

private struct ActionGateKey: EnvironmentKey { static let defaultValue: ActionGate? = nil }
extension EnvironmentValues {
    var actionGate: ActionGate? {
        get { self[ActionGateKey.self] }
        set { self[ActionGateKey.self] = newValue }
    }
}

private struct ActionGateModifier: ViewModifier {
    @StateObject private var gate = ActionGate()
    func body(content: Content) -> some View { content.environment(\.actionGate, gate) }
}

extension View {
    /// Siblings of a running `AsyncButton` (also plain buttons marked `.disabledWhileBusy()`) are disabled until it finishes.
    func actionGate() -> some View { modifier(ActionGateModifier()) }
}

private struct OptionalGateObserver: ViewModifier {
    @Environment(\.actionGate) private var gate
    func body(content: Content) -> some View {
        if let gate { content.modifier(GateDisabled(gate: gate)) } else { content }
    }
}
private struct GateDisabled: ViewModifier {
    @ObservedObject var gate: ActionGate
    func body(content: Content) -> some View { content.disabled(gate.busy) }
}
extension View {
    func disabledWhileBusy() -> some View { modifier(OptionalGateObserver()) }
}

// MARK: The button

/// A button whose action is async. While it runs: a small spinner replaces the label's leading edge, the button is
/// disabled (so a second tap does nothing), its siblings in the same gated sheet are disabled, and VoiceOver hears
/// "Sending" and then "Done". It comes back by itself when the action ends, whatever the result.
struct AsyncButton<Label: View>: View {
    var role: ButtonRole? = nil
    var announce = true
    let action: () async -> Void
    @ViewBuilder let label: Label

    @Environment(\.actionGate) private var gate
    @State private var guardState = InFlightGuard()
    @State private var inFlight = false

    var body: some View {
        Button(role: role) {
            guard guardState.begin() else { return }
            inFlight = true
            gate?.enter()
            if announce { UIAccessibility.post(notification: .announcement, argument: tr("Sending")) }
            Task { @MainActor in
                await action()
                inFlight = false
                guardState.end()
                gate?.leave()
                if announce { UIAccessibility.post(notification: .announcement, argument: tr("Done")) }
            }
        } label: {
            HStack(spacing: Theme.Space.s) {
                if inFlight { ProgressView().controlSize(.small).accessibilityHidden(true) }
                label
            }
        }
        .disabled(inFlight)
        .modifier(OptionalGateObserver())
        .accessibilityValue(inFlight ? Text(tr("Sending")) : Text(verbatim: ""))
    }
}

extension AsyncButton where Label == Text {
    init(_ title: String, role: ButtonRole? = nil, announce: Bool = true, action: @escaping () async -> Void) {
        self.init(role: role, announce: announce, action: action) { Text(verbatim: title) }
    }
}
