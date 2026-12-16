#if DEBUG
import Foundation

/// Simulator walk-through of the join flow (Debug only). Launch with `-uiTestSeed empty -joinDemo ok|push|fail`.
/// A fake owner "Sam" makes a shared streak in an in-memory public store; the invite link is written to
/// `<tmp>/join-link.txt` so `xcrun simctl openurl` can open it. `push`: the join push is refused (CKError 12 on Production).
/// `fail`: the first step of the first "Ask to join" fails (offline), then the retry works.
enum DebugJoinDemo {
    private final class Owner: LocalStore {
        var data = AppData()
        var snapshot: AppData { data }
        func update(_ change: (inout AppData) -> Void) { change(&data) }
    }
    private static var keep: [AnyObject] = []

    static var mode: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-joinDemo"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }

    static func makeModel(repo: FunStreakRepository, mode: String) -> AppModel {
        UserDefaults.standard.removeObject(forKey: "displayName")     // a brand-new person: the name step shows
        let db = InMemoryPublicDB()
        let owner = Owner()
        let tz = TimeZone.current
        let sync = PublicStreakSync(store: db.store(for: "_sam"), local: owner, keys: InMemoryKeyStore(), now: { Date() }, timeZone: tz,
                                    displayName: { "Sam" })
        let read = Habit(name: "Read", emoji: "📖")
        owner.data.habits = [read]
        let id = UUID()
        let today = sync.today
        owner.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily,
                                                                                 startDay: today, firstWeekday: 2),
                                                 members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Sam", habitID: read.id,
                                                                              joinDay: today, isCreator: true, timeZoneID: tz.identifier)],
                                                 createdDay: today)]
        let m = AppModel(repository: repo, backend: nil, publicStore: db.store(for: "_me"), keyStore: InMemoryKeyStore())
        keep = [db, owner, sync]
        Task { @MainActor in
            try? await sync.share(id)
            guard let url = try? sync.link(id).url else { return }
            try? url.absoluteString.write(toFile: NSTemporaryDirectory() + "join-link.txt", atomically: true, encoding: .utf8)
            if mode == "push" { db.failSubscribe = .schemaNotReady }
            // The same call a tapped funstreak://join link makes.
            if let link = JoinLink.parse(url) { await m.openJoinLink(link) }
            if mode == "fail" { db.failNext = .offline }        // only "Ask to join" fails; "Try again" works
        }
        return m
    }
}
#endif
