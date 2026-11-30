import XCTest
@testable import FunStreak

/// Plan §3.9 cases 13, 20, 21, 22 and model-level checks for M1.
final class M1ModelTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Los_Angeles")!
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = tz
        return c
    }

    private func date(_ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))!
    }

    // 20 (D6): bedtimes after midnight

    func test20_bedtimeAfterMidnightSettlesAtNextWake() {
        let settler = SleepSettler(calendar: cal)
        let late = SleepSettings(bedtimeMinutes: 30, wakeMinutes: 7 * 60, thresholdMinutes: 10)   // 00:30
        XCTAssertEqual(settler.bedtime(night: date(3, 10), settings: late), date(3, 11, 0, 30))
        XCTAssertEqual(settler.settleTime(night: date(3, 10), settings: late), date(3, 11, 7))
        let veryLate = SleepSettings(bedtimeMinutes: 2 * 60 + 59, wakeMinutes: 9 * 60, thresholdMinutes: 10)
        XCTAssertEqual(settler.settleTime(night: date(3, 10), settings: veryLate), date(3, 11, 9))
        // Evening bedtimes are unchanged.
        XCTAssertEqual(settler.settleTime(night: date(3, 10), settings: SleepSettings()), date(3, 11, 7))
    }

    func test20_latestBedtimeRuleUpTo3am() {
        XCTAssertTrue(BedtimeRule.allows(bedtime: 30, latest: 60))            // 00:30 under a 01:00 rule
        XCTAssertTrue(BedtimeRule.allows(bedtime: 23 * 60, latest: 60))
        XCTAssertFalse(BedtimeRule.allows(bedtime: 90, latest: 60))           // 01:30 is later than 01:00
        XCTAssertTrue(BedtimeRule.allows(bedtime: 2 * 60 + 59, latest: 3 * 60))
        XCTAssertTrue(BedtimeRule.isValidRule(3 * 60))
        XCTAssertTrue(BedtimeRule.isValidRule(22 * 60))
        XCTAssertFalse(BedtimeRule.isValidRule(3 * 60 + 30))
        let strict = BedtimeRule.strictest([(group: "Family", latest: 60), (group: "Friends", latest: 23 * 60 + 30)])
        XCTAssertEqual(strict?.group, "Friends")
        XCTAssertEqual(strict?.latest, 23 * 60 + 30)
    }

    // 13: DST with a bedtime after midnight. US clocks jump 02:00 → 03:00 on 2026-03-08.
    func test13_afterMidnightBedtimeOnDSTNight() {
        let settler = SleepSettler(calendar: cal)
        let s = SleepSettings(bedtimeMinutes: 60, wakeMinutes: 7 * 60, thresholdMinutes: 10)
        let bed = settler.bedtime(night: date(3, 7), settings: s)
        let wake = settler.settleTime(night: date(3, 7), settings: s)
        XCTAssertEqual(bed, date(3, 8, 1))
        XCTAssertEqual(wake.timeIntervalSince(bed), 5 * 3600)   // 6 clock hours, 5 real hours
    }

    // 21: night key

    func test21_nightKeyIsTheEveningTheNightStarts() {
        XCTAssertEqual(NightKey.night(for: date(3, 11, 0, 20), in: tz), LocalDay(year: 2026, month: 3, day: 10))
        XCTAssertEqual(NightKey.night(for: date(3, 10, 23), in: tz), LocalDay(year: 2026, month: 3, day: 10))
        XCTAssertEqual(NightKey.night(for: date(3, 11, 7), in: tz), LocalDay(year: 2026, month: 3, day: 10))
    }

    func test21_tapAfterMidnightCountsForLastNight() {
        let model = AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: cal),
                             nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.date(3, 11, 0, 20) })
        let habit = model.addHabit(name: "Sleep", emoji: "😴", sleep: SleepSettings(bedtimeMinutes: 30, wakeMinutes: 420, thresholdMinutes: 10))
        model.toggleToday(habit: habit.id)
        XCTAssertEqual(model.data.results.first?.day, LocalDay(year: 2026, month: 3, day: 10))
    }

    func test_uncheckIsStoredAsNoneWithTimeZone() {
        let model = AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: cal),
                             nightStore: InMemoryNightStore(), screenTime: NoScreenTime(), now: { self.date(3, 10, 9) })
        let habit = model.addHabit(name: "Run", emoji: "🏃")
        model.toggleToday(habit: habit.id)
        model.toggleToday(habit: habit.id)
        XCTAssertEqual(model.data.results.count, 1)
        XCTAssertEqual(model.data.results.first?.status, ResultStatus.none)
        XCTAssertEqual(model.data.results.first?.timeZoneID, tz.identifier)
    }

    func test_nightStoreIsPerHabit() {
        let store = InMemoryNightStore()
        var clock = date(3, 10, 23)
        let model = AppModel(repository: InMemoryRepository(), calculator: StreakCalculator(calendar: cal),
                             nightStore: store, screenTime: NoScreenTime(), now: { clock })
        let a = model.addHabit(name: "Sleep A", emoji: "😴", sleep: SleepSettings())
        let b = model.addHabit(name: "Sleep B", emoji: "🛌", sleep: SleepSettings())
        model.toggleToday(habit: a.id)
        model.toggleToday(habit: b.id)
        store.markFailed(date(3, 10), habit: a.id)
        store.markEnded(date(3, 10), habit: a.id)
        store.markEnded(date(3, 10), habit: b.id)
        clock = date(3, 11, 8)
        model.refresh()
        XCTAssertEqual(model.current(habit: a.id), 0)
        XCTAssertEqual(model.current(habit: b.id), 1)
        XCTAssertTrue(model.data.results.allSatisfy(\.settled))
    }

    // 22: migration

    private func tempURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("funstreak.json")
    }

    private func v1JSON(extraCheckIn: Any? = nil) -> Data {
        let habit = "11111111-1111-1111-1111-111111111111"
        let sam = "22222222-2222-2222-2222-222222222222"
        let me = AppData.meID.uuidString
        func ref(_ d: Date) -> Double { d.timeIntervalSinceReferenceDate }
        var checkIns: [Any] = [
            ["habitID": habit, "memberID": me, "day": ref(date(3, 8))],
            ["habitID": habit, "memberID": me, "day": ref(date(3, 9))],
            ["habitID": habit, "memberID": sam, "day": ref(date(3, 9))],
        ]
        if let extraCheckIn { checkIns.append(extraCheckIn) }
        let file: [String: Any] = [
            "habits": [["id": habit, "name": "Run", "emoji": "🏃"]],
            "groups": [["id": "33333333-3333-3333-3333-333333333333", "name": "Fam", "habitID": habit,
                        "members": [["id": me, "name": "Me"], ["id": sam, "name": "Sam"]]]],
            "checkIns": checkIns,
        ]
        return try! JSONSerialization.data(withJSONObject: file)
    }

    func test22_migratesV1WithBackupAndDemoGroup() throws {
        let url = tempURL()
        try v1JSON().write(to: url)
        let repo = JSONFileRepository(url: url, now: { self.date(3, 10, 12) }, timeZone: tz)
        let data = try repo.load()
        XCTAssertEqual(data.version, 2)
        XCTAssertEqual(data.habits.map(\.name), ["Run"])
        XCTAssertEqual(data.results.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.backupURL.path))
        let g = try XCTUnwrap(data.groups.first)
        XCTAssertTrue(g.isDemo)
        XCTAssertEqual(Set(g.members.map(\.name)), ["Me", "Sam"])
        XCTAssertEqual(g.members.first { $0.name == "Sam" }?.isDemo, true)
        XCTAssertEqual(g.links.count, 2)
        XCTAssertEqual(g.createdDay, LocalDay(year: 2026, month: 3, day: 7))
        // Saved in the new format: a second load returns the same data and keeps the first backup.
        XCTAssertEqual(try repo.load(), data)
    }

    func test22_partialFileKeepsWhatReads() throws {
        let url = tempURL()
        try v1JSON(extraCheckIn: ["habitID": "not-a-uuid", "day": "yesterday"]).write(to: url)
        let data = try JSONFileRepository(url: url, now: { self.date(3, 10, 12) }, timeZone: tz).load()
        XCTAssertEqual(data.results.count, 3)
        XCTAssertEqual(data.groups.count, 1)
    }

    func test22_corruptFileStartsEmptyButKeepsBackup() throws {
        let url = tempURL()
        try Data("{ not json".utf8).write(to: url)
        let repo = JSONFileRepository(url: url, now: { self.date(3, 10, 12) }, timeZone: tz)
        XCTAssertEqual(try repo.load(), AppData())
        XCTAssertEqual(try Data(contentsOf: repo.backupURL), Data("{ not json".utf8))
    }

    func test22_damagedNewFormatKeepsGoodEntries() throws {
        let url = tempURL()
        let good = AppData(habits: [Habit(name: "Run", emoji: "🏃")], groups: [], results: [])
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as! [String: Any]
        json["habits"] = (json["habits"] as! [Any]) + [["name": 5]]
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let data = try JSONFileRepository(url: url, timeZone: tz).load()
        XCTAssertEqual(data.habits.map(\.name), ["Run"])
    }
}
