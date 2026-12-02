import XCTest
@testable import FunStreak

final class TestClock {
    var date: Date
    init(_ date: Date) { self.date = date }
    func advance(days: Int) { date = date.addingTimeInterval(Double(days) * 86_400) }
}

/// One pretend phone: its own data, its own view of the fake cloud, and the group logic on top.
final class Phone: LocalStore {
    let user: UserID
    let backend: InMemoryBackend
    private(set) var sharing: GroupSharing!
    var data = AppData()

    static let tz = TimeZone(identifier: "America/Los_Angeles")!

    init(_ user: UserID, cloud: InMemoryCloud, clock: TestClock, name: String? = nil) {
        self.user = user
        backend = cloud.backend(for: user)
        sharing = GroupSharing(backend: backend, store: self, now: { clock.date }, timeZone: Phone.tz,
                               displayName: { name ?? user })
    }

    var snapshot: AppData { data }

    func update(_ change: (inout AppData) -> Void) { change(&data) }

    var today: LocalDay { sharing.today }

    /// A local group with me in it and one habit linked, like the app makes before sharing.
    @discardableResult
    func makeGroup(name: String = "Family", habit: String = "Run", emoji: String = "🏃", done: Int = 0) -> (group: UUID, habit: UUID) {
        let h = Habit(name: habit, emoji: emoji)
        data.habits.append(h)
        let day = today
        let me = Membership(memberID: AppData.meID, name: "Me", joinedAt: sharing.now(), joinDay: day, timeZoneID: Phone.tz.identifier, heartbeatDays: [day])
        let g = FriendGroup(name: name, createdAt: sharing.now(), createdDay: day, members: [me],
                            links: [GroupLink(memberID: AppData.meID, habitID: h.id, isSleep: false, linkedDay: day)])
        data.groups.append(g)
        for i in 0..<done {
            data.results.append(DayResult(memberID: AppData.meID, habitID: h.id, day: day.adding(-i), status: .done,
                                          updatedAt: sharing.now(), timeZoneID: Phone.tz.identifier, settled: i > 0))
        }
        return (g.id, h.id)
    }

    /// Links one more of my habits into a group (like the toggle on the group screen).
    func link(_ habit: Habit, in group: UUID, from day: LocalDay? = nil) {
        data.habits.append(habit)
        let i = data.groups.firstIndex { $0.id == group }!
        data.groups[i].links.append(GroupLink(memberID: AppData.meID, habitID: habit.id, isSleep: false, linkedDay: day ?? today))
    }

    func group(_ id: UUID) -> FriendGroup? { data.groups.first { $0.id == id } }

    /// Records a plain "done" check-in for my own habit today, like a tap on my phone.
    func checkIn(_ habit: UUID) {
        data.results.append(DayResult(memberID: AppData.meID, habitID: habit, day: today, status: .done,
                                      updatedAt: sharing.now(), timeZoneID: Phone.tz.identifier, settled: true))
    }

    func member(_ id: UUID, _ user: UserID) -> Membership? {
        group(id)?.members.first { $0.memberID == UserKey.uuid(user) }
    }
}

/// Runs everyone's reconcile a few times, like phones waking up in turn.
func converge(_ phones: [Phone], rounds: Int = 6, file: StaticString = #filePath, line: UInt = #line) async {
    for _ in 0..<rounds {
        for p in phones {
            do {
                let failures = try await p.sharing.reconcile()
                for (group, error) in failures { XCTFail("reconcile of \(group) failed for \(p.user): \(error)", file: file, line: line) }
            } catch { XCTFail("reconcile failed for \(p.user): \(error)", file: file, line: line) }
        }
    }
}
