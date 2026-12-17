#if DEBUG
import Foundation
import UIKit

/// Simulator reproduction of "a friend's check-in is in my Feed but not on the group page" (Debug only).
/// Launch with `-uiTestSeed empty -noCloud -friendDemo <trigger>` (trigger: push, poll, open).
/// Real sync on an in-memory public store: friend Sam owns a daily group "Read Together", Mia and I are in it (joined two
/// days ago, so everyone counts today). `-friendCheckInAfter N` (default 12): Sam checks in N seconds after launch and
/// publishes; then `push` sends me the silent push for that group, `poll` leaves it to my Feed/group-page polling, `open`
/// waits for the app to come back to the foreground. `-friendPhoto`: Sam's check-in carries a photo post.
/// `-friendZone Asia/Tokyo`: Sam's phone is in that time zone.
enum DebugFriendDemo {
    private final class Phone: LocalStore {
        var data = AppData()
        var snapshot: AppData { data }
        func update(_ change: (inout AppData) -> Void) { change(&data) }
    }
    private static var keep: [AnyObject] = []
    /// Shifts every phone's clock during setup (joins two days ago), then 0.
    private static var offset: TimeInterval = 0
    static func now() -> Date { Date().addingTimeInterval(offset) }

    static var trigger: String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-friendDemo"), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
    static var active: Bool { trigger != nil }
    private static func arg(_ name: String) -> String? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
        return a[i + 1]
    }
    /// What happened when, for the UI test and the report (seconds since launch).
    static var timeline: [String] = []
    private static let start = Date()
    static func note(_ s: String) { timeline.append(String(format: "%.1f s %@", Date().timeIntervalSince(start), s)) }

    static func makeModel(repo: FunStreakRepository) -> AppModel {
        UserDefaults.standard.set("Lena", forKey: "displayName")
        let db = InMemoryPublicDB(now: { now() })
        let samZone = TimeZone(identifier: arg("-friendZone") ?? "") ?? .current
        let sam = Phone(), mia = Phone()
        let samSync = PublicStreakSync(store: db.store(for: "_sam"), local: sam, keys: InMemoryKeyStore(), now: { now() }, timeZone: samZone,
                                       displayName: { "Sam" })
        let miaSync = PublicStreakSync(store: db.store(for: "_mia"), local: mia, keys: InMemoryKeyStore(), now: { now() }, timeZone: .current,
                                       displayName: { "Mia" })
        if !ProcessInfo.processInfo.arguments.contains("-friendMidnight") { samSync.dayStartFrom = { .distantPast } }
        miaSync.dayStartFrom = { .distantPast }
        let m = AppModel(repository: repo, now: { now() }, backend: nil, publicStore: db.store(for: "_me"), keyStore: InMemoryKeyStore())
        keep = [db, sam, mia, samSync, miaSync]
        offset = -2 * 86_400
        switchTabs()
        let read = Habit(name: "Read", emoji: "📖")
        sam.data.habits = [read]
        let id = UUID()
        let day0 = samSync.today
        sam.data.sharedStreaks = [SharedStreak(id: id, goal: SharedStreakGoal(name: "Read Together", emoji: "📖", schedule: .daily, rule: .majority,
                                                                               startDay: day0, firstWeekday: 2),
                                               members: [SharedStreakMember(memberID: AppData.meID, userID: nil, name: "Sam", habitID: read.id,
                                                                            joinDay: day0, isCreator: true, timeZoneID: samZone.identifier)],
                                               createdDay: day0)]
        Task { @MainActor in
            do {
                try await samSync.share(id)
                let link = try samSync.link(id)
                // Mia joins, then me (my join is the app's own flow).
                let miaRead = Habit(name: "Read", emoji: "📗"); mia.data.habits = [miaRead]
                try await miaSync.requestJoin(try await miaSync.openInvite(link), habit: miaRead.id)
                await m.openJoinLink(link)
                await m.finishPublicJoin(linking: nil)
                _ = await samSync.reconcileAll()
                try await samSync.answer(id, request: "_mia", yes: true)
                try await samSync.answer(id, request: "_me", yes: true)
                for _ in 0..<3 { _ = await miaSync.reconcileAll(); _ = await samSync.reconcileAll(); await m.syncGroups(force: true) }
                offset = 0                                              // two days later: now; everyone counts today
                for _ in 0..<2 { _ = await miaSync.reconcileAll(); _ = await samSync.reconcileAll(); await m.syncGroups(force: true) }
                note("ready")
                // `-myPost`: I check in and post a photo with a note (for the edit / delete tests on my own post).
                if ProcessInfo.processInfo.arguments.contains("-myPost"),
                   let h = m.sharedStreak(id)?.members.last(where: { $0.memberID == AppData.meID })?.habitID,
                   let art = UIImage(named: "hero-day")?.jpegData(compressionQuality: 0.9) {
                    m.toggleToday(habit: h, confirmed: true)
                    m.postPrompt = nil                           // posted here, so no "Share a Moment" sheet
                    let r = await m.post(id, image: art, caption: "Read on the bus")
                    note("my post: \(r)")
                    try? await Task.sleep(for: .seconds(1))
                    m.postPrompt = nil                           // in case the prompt came after the check-in
                }
            } catch { note("setup failed: \(error)") }
            let after = Double(arg("-friendCheckInAfter") ?? "") ?? 12
            try? await Task.sleep(for: .seconds(after))
            // Sam checks in (and posts a photo), on Sam's phone.
            let today = samSync.today
            sam.data.results.append(DayResult(memberID: AppData.meID, habitID: read.id, day: today, status: .done, updatedAt: now(),
                                              timeZoneID: samZone.identifier))
            samSync.feedMarks = { _ in FeedMarks(cur: 3, best: 3, marks: []) }
            if ProcessInfo.processInfo.arguments.contains("-friendPhoto"), let art = UIImage(named: "hero-day"),
               let data = DualPhotoCompositor.compose(back: art, selfie: UIImage(named: "avatar_12")).jpegData(compressionQuality: 0.9) {
                try? await samSync.post(id, image: data, caption: "Read on the train")
            }
            _ = await samSync.reconcileAll()
            note("Sam checked in and published")
            if trigger == "push", let pub = m.sharedStreak(id)?.pub, let k = try? m.publicSync?.streakKey(id, generation: pub.generation) {
                note("push sent")
                await m.refreshForPush(subscription: "ss-" + k.tag)
                note("push handled")
            }
        }
        return m
    }

    /// `-friendTabs "1@32,0@50"`: switch to tab 1 at 32 s after launch, then tab 0 at 50 s (as a person would). The UI test
    /// uses this, without `-selectedTab`: a launch argument shadows the stored tab, so a tap or a set would snap back.
    private static func switchTabs() {
        for part in (arg("-friendTabs") ?? "").split(separator: ",") {
            let p = part.split(separator: "@")
            guard p.count == 2, let tab = Int(p[0]), let at = Double(p[1]) else { continue }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(0, at - Date().timeIntervalSince(start))))
                UserDefaults.standard.set(tab, forKey: "selectedTab")
                note("tab \(tab)")
            }
        }
    }
}
#endif
