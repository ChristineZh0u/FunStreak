import Foundation

struct Habit: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var sleep: SleepSettings?   // set for a Sleep habit. Daily only in v1.
}

struct Member: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String

    /// The owner is stored as "Me" but shown in the chosen app language.
    var displayName: String { id == AppData.meID ? tr("Me") : name }
}

struct FriendGroup: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var habitID: Habit.ID
    var members: [Member]
}

/// One person did one habit on one day. `day` is stored as the start of the local day.
struct CheckIn: Codable, Hashable {
    var habitID: Habit.ID
    var memberID: Member.ID
    var day: Date
}

struct AppData: Codable, Equatable {
    var habits: [Habit] = []
    var groups: [FriendGroup] = []
    var checkIns: [CheckIn] = []

    /// The device owner. A fixed id so the owner is the same person in every group.
    static let meID = UUID(uuidString: "00000000-0000-0000-0000-00000000000E")!
    static let me = Member(id: meID, name: "Me")
}
