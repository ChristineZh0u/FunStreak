import Foundation

/// The name other people see (docs/NOTIFY_JOIN_PLAN.md 4): 1 to 30 characters, never a placeholder. One rule for every place a
/// name is sent, and one for every place a name that arrived is shown.
enum NameRule {
    static let maxLength = 30
    /// Placeholders in every language the app is shown in: the default "Me" and the fallback "Someone" are never real names.
    static let placeholders: Set<String> = ["me", "我", "someone", "某人", "friend", "朋友"]

    /// The name to send, or nil when it does not pass (empty, too long, only punctuation, or a placeholder).
    static func check(_ raw: String) -> String? {
        let name = Limits.clean(raw, max: 200).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= maxLength, name.contains(where: { $0.isLetter || $0.isNumber }),
              !placeholders.contains(name.lowercased()) else { return nil }
        return name
    }

    /// A name that arrived from someone else, for showing: cleaned, or "Someone" when it is empty or a placeholder.
    static func display(_ raw: String?) -> String {
        let name = Limits.clean(raw ?? "", max: 40).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || placeholders.contains(name.lowercased()) ? tr("Someone") : name
    }
}
