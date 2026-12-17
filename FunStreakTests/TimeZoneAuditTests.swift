import XCTest
@testable import FunStreak

/// docs: times are saved as instants (UTC) and shown in the reader's zone; a streak day is the person's own calendar day,
/// judged in their own zone, and never turned into a UTC date. A US + China group, US DST days and a traveler.
final class TimeZoneAuditTests: XCTestCase {
    let la = TimeZone(identifier: "America/Los_Angeles")!
    let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    let utc = TimeZone(identifier: "UTC")!

    func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0, _ tz: TimeZone) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        return c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }
    func day(_ y: Int, _ m: Int, _ d: Int) -> LocalDay { LocalDay(year: y, month: m, day: d) }

    /// One instant, two calendar days: 07:30 UTC is 23:30 in LA (the 14th) and 15:30 in Shanghai (the 15th).
    func testAUSAndChinaGroupOverMidnightKeepEachPersonsOwnDay() {
        let instant = at(2027, 1, 15, 7, 30, utc)
        XCTAssertEqual(DayClock.day(for: instant, in: la), day(2027, 1, 14))
        XCTAssertEqual(DayClock.day(for: instant, in: shanghai), day(2027, 1, 15))
        // 8 hours later both are on the 15th (LA 07:30, Shanghai 23:30).
        let later = instant.addingTimeInterval(8 * 3600)
        XCTAssertEqual(DayClock.day(for: later, in: la), day(2027, 1, 15))
        XCTAssertEqual(DayClock.day(for: later, in: shanghai), day(2027, 1, 15))
        // Shanghai at 03:00 is still the day before (the 4 AM day start), for everyone who reads the record.
        XCTAssertEqual(DayClock.day(for: at(2027, 1, 16, 3, 0, shanghai), in: shanghai), day(2027, 1, 15))
    }

    /// China has no DST: Shanghai stays UTC+8 and its days stay 24 h while LA's spring day is 23 h.
    func testUSDSTDaysDoNotMoveChinaDays() {
        for d in [day(2027, 3, 13), day(2027, 3, 14), day(2027, 11, 6), day(2027, 11, 7)] {
            XCTAssertEqual(shanghai.secondsFromGMT(for: d.start(in: shanghai)), 8 * 3600)
            XCTAssertEqual(DayClock.end(of: d, in: shanghai).timeIntervalSince(DayClock.start(of: d, in: shanghai)), 24 * 3600, "\(d)")
        }
        XCTAssertEqual(DayClock.end(of: day(2027, 3, 13), in: la).timeIntervalSince(DayClock.start(of: day(2027, 3, 13), in: la)), 23 * 3600)
        // The gap between the two zones is 16 h before the US change and 15 h after it.
        let before = at(2027, 3, 13, 12, 0, la), after = at(2027, 3, 15, 12, 0, la)
        XCTAssertEqual(shanghai.secondsFromGMT(for: before) - la.secondsFromGMT(for: before), 16 * 3600)
        XCTAssertEqual(shanghai.secondsFromGMT(for: after) - la.secondsFromGMT(for: after), 15 * 3600)
    }

    /// A traveler: LA on the 14th, flies to Shanghai and checks in on the 16th there. The 15th is skipped by the jump, so
    /// the streak goes on; the LA day keeps its LA zone (past days are not rewritten). Flying back repeats a date instead.
    func testATravelerKeepsTheStreakAndPastDaysKeepTheirZone() {
        let out: [(day: LocalDay, timeZoneID: String)] = [(day(2027, 1, 14), la.identifier), (day(2027, 1, 16), shanghai.identifier)]
        let skipped = DayStreak.skippedDays(out)
        XCTAssertEqual(skipped, [day(2027, 1, 15)])
        XCTAssertEqual(DayStreak.current(Set(out.map(\.day)), today: day(2027, 1, 16), skipped: skipped), 2)
        XCTAssertEqual(out[0].timeZoneID, la.identifier)
        let back: [(day: LocalDay, timeZoneID: String)] = [(day(2027, 1, 16), shanghai.identifier), (day(2027, 1, 18), la.identifier)]
        XCTAssertTrue(DayStreak.skippedDays(back).isEmpty, "going west never skips a day")
    }

    /// A day result is saved as an instant ("...Z") plus the zone it was judged in, and reads back the same.
    func testADayResultIsSavedAsAnInstantAndAZone() throws {
        let t = at(2027, 1, 15, 23, 30, shanghai)
        let p = ResultPayload(habitID: UUID(), day: day(2027, 1, 15), status: .done, updatedAt: t, timeZoneID: shanghai.identifier, settled: false)
        let json = String(decoding: SharedCodec.encode(p), as: UTF8.self)
        XCTAssertTrue(json.contains("\"updatedAt\":\"2027-01-15T15:30:00Z\""), json)
        XCTAssertTrue(json.contains("\"timeZoneID\":\"Asia\\/Shanghai\""), json)
        XCTAssertTrue(json.contains("\"day\":\"2027-01-15\""), "the day is the calendar date, not a UTC date: \(json)")
        let r = DayResult(memberID: UUID(), habitID: UUID(), day: day(2027, 1, 15), status: .done, updatedAt: t, timeZoneID: shanghai.identifier)
        let back = try JSONDecoder().decode(DayResult.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back.updatedAt, t); XCTAssertEqual(back.day, r.day); XCTAssertEqual(back.timeZoneID, "Asia/Shanghai")
    }

    /// Shown times follow the reader: the same instant is 23:30 in Shanghai and 07:30 in LA; Chinese dates read in Chinese.
    func testShownTimesAreTheReadersZoneAndLanguage() {
        let t = at(2027, 1, 15, 23, 30, shanghai)
        func digits(_ s: String) -> String { s.filter { $0.isNumber || $0 == ":" } }
        XCTAssertTrue(["23:30", "11:30"].contains(digits(DateText.shortTime(t, language: .zhHans, timeZone: shanghai))))
        XCTAssertTrue(["07:30", "7:30"].contains(digits(DateText.shortTime(t, language: .en, timeZone: la))))
        let zhDay = DateText.shortDay(day(2027, 1, 15), language: .zhHans, timeZone: shanghai)
        XCTAssertTrue(zhDay.contains("1月15日") && zhDay.contains("周"), zhDay)
        XCTAssertEqual(DateText.shortDay(day(2027, 1, 15), language: .zhHans, timeZone: la), zhDay, "a day key is the same date everywhere")
    }

    /// The chosen language keeps the phone's region and 12/24-hour setting.
    func testTheChosenLanguageKeepsThePhonesHourSetting() {
        for lang in [AppLanguage.en, .zhHans] {
            XCTAssertEqual(lang.locale.hourCycle, Locale.current.hourCycle, "\(lang)")
            XCTAssertEqual(lang.locale.region, Locale.current.region, "\(lang)")
        }
        XCTAssertEqual(AppLanguage.zhHans.locale.language.languageCode, .chinese)
        XCTAssertEqual(AppLanguage.zhHans.locale.language.script, .hanSimplified)
        XCTAssertEqual(AppLanguage.en.locale.language.languageCode, .english)
    }

    /// My post can be edited today and yesterday only: friends' phones accept a post record saved at most 2 days from its day.
    func testPostsAreEditableTodayAndYesterdayOnly() {
        let today = day(2027, 1, 15)
        XCTAssertTrue(PublicStreakSync.isEditable(today, today: today))
        XCTAssertTrue(PublicStreakSync.isEditable(today.adding(-1), today: today))
        XCTAssertFalse(PublicStreakSync.isEditable(today.adding(-2), today: today), "older posts: Delete only")
    }
}
