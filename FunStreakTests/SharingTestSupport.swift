import XCTest
@testable import FunStreak

final class TestClock {
    var date: Date
    init(_ date: Date) { self.date = date }
    func advance(days: Int) { date = date.addingTimeInterval(Double(days) * 86_400) }
}

/// One pretend phone: its own data and its own view of the fake cloud. The shared-streak tests put a
/// `SharedStreakSharing` on top.
final class Phone: LocalStore {
    let user: UserID
    let backend: InMemoryBackend
    var data = AppData()

    static let tz = TimeZone(identifier: "America/Los_Angeles")!

    init(_ user: UserID, cloud: InMemoryCloud, clock: TestClock, name: String? = nil) {
        self.user = user
        backend = cloud.backend(for: user)
    }

    var snapshot: AppData { data }

    func update(_ change: (inout AppData) -> Void) { change(&data) }
}

/// The email the fake iCloud knows each test person by.
func email(_ user: UserID) -> String { "\(user.lowercased())@example.com" }
