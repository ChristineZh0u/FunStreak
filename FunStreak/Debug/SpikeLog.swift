import Foundation

/// Pass/fail log for the M0 CloudKit spike. Kept in UserDefaults so it survives relaunches.
/// Developer-only text, so it is not translated.
final class SpikeLog: ObservableObject {
    enum Kind: String, Codable { case pass = "PASS", fail = "FAIL", info = "INFO" }

    struct Line: Codable, Identifiable, Equatable {
        var id = UUID()
        var at: Date
        var kind: Kind
        var check: String
        var detail: String
    }

    static let shared = SpikeLog()

    @Published private(set) var lines: [Line] = []
    private let defaults: UserDefaults
    private let key = "m0SpikeLog"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode([Line].self, from: data) {
            lines = saved
        }
    }

    func add(_ kind: Kind, _ check: String, _ detail: String = "", at: Date = Date()) {
        let line = Line(at: at, kind: kind, check: check, detail: detail)
        DispatchQueue.main.async {
            self.lines.append(line)
            self.defaults.set(try? JSONEncoder().encode(self.lines), forKey: self.key)
        }
    }

    func clear() {
        lines = []
        defaults.removeObject(forKey: key)
    }

    var summary: String {
        let pass = lines.filter { $0.kind == .pass }.count
        let fail = lines.filter { $0.kind == .fail }.count
        return "\(pass) pass, \(fail) fail"
    }

    /// The text the user copies and sends back.
    var text: String {
        let f = ISO8601DateFormatter()
        return (["Fun Streak M0 spike log (\(summary))"] + lines.map {
            "\(f.string(from: $0.at)) \($0.kind.rawValue) \($0.check)\($0.detail.isEmpty ? "" : ": \($0.detail)")"
        }).joined(separator: "\n")
    }
}
