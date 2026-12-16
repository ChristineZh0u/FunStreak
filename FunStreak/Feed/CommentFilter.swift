import Foundation

/// A small on-device word list (App Review 1.2, plan 4): a match refuses a send and hides someone else's comment behind
/// "Hidden comment". English words match whole words only (so "Scunthorpe" passes); Chinese phrases match anywhere.
/// Honest limit: a word list is weak. Groups are invite only; Report and Hide person are the real tools.
enum CommentFilter {
    static let english: Set<String> = [
        "fuck", "fucking", "fucker", "shit", "bitch", "bastard", "cunt", "dick", "asshole", "slut", "whore", "nigger", "nigga",
        "faggot", "retard", "rape", "rapist", "kys", "porn", "nude", "nudes",
    ]
    static let chinese: [String] = ["傻逼", "傻屄", "操你", "草你", "妈的", "他妈的", "去死", "婊子", "贱人", "强奸", "约炮", "裸照", "色情"]

    /// True when the text should not be posted or shown without a tap.
    static func blocks(_ text: String) -> Bool {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        if chinese.contains(where: { folded.contains($0) }) { return true }
        // simple look-alikes: 0 o, 1 i, 3 e, 4 a, 5 s, @ a, $ s
        let map: [Character: Character] = ["0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "@": "a", "$": "s"]
        let mapped = String(folded.map { map[$0] ?? $0 })
        let words = mapped.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return words.contains(where: english.contains)
    }
}
