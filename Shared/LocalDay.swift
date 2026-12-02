import Foundation

/// A calendar date in someone's own time zone, stored as "YYYY-MM-DD".
/// Text keys do not shift when time zones or clocks change, and compare the same on every phone.
struct LocalDay: Hashable, Comparable, Codable, CustomStringConvertible {
    let year: Int
    let month: Int
    let day: Int

    /// Gregorian in UTC, used only for date arithmetic on the label itself (adding days, counting days).
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init?(_ text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    /// The local date of `date` in `timeZone`.
    init(_ date: Date, in timeZone: TimeZone = .current) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        let parts = c.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    private var utcMidnight: Date { Self.utc.date(from: DateComponents(year: year, month: month, day: day))! }

    func adding(_ days: Int) -> LocalDay { LocalDay(Self.utc.date(byAdding: .day, value: days, to: utcMidnight)!, in: Self.utc.timeZone) }

    /// Whole days from `self` to `other` (positive when `other` is later).
    func days(to other: LocalDay) -> Int { Self.utc.dateComponents([.day], from: utcMidnight, to: other.utcMidnight).day! }

    /// Local midnight that starts this date in `timeZone`.
    func start(in timeZone: TimeZone) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c.startOfDay(for: c.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!)
    }

    /// Local midnight that ends this date in `timeZone`.
    func end(in timeZone: TimeZone) -> Date { adding(1).start(in: timeZone) }

    /// Gregorian weekday of this date, 1=Sunday ... 7=Saturday. Time-zone independent for a civil date.
    var weekday: Int { Self.utc.component(.weekday, from: utcMidnight) }

    static func < (a: LocalDay, b: LocalDay) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let value = LocalDay(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(text)"))
        }
        self = value
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
}

/// A sleep night is named by the evening it starts. A tap at 00:20 belongs to the previous date.
/// Rule: the local date of (time − 12 h). Used by the app and the Screen Time extension.
enum NightKey {
    static func night(for date: Date, in timeZone: TimeZone = .current) -> LocalDay {
        LocalDay(date.addingTimeInterval(-12 * 3600), in: timeZone)
    }
}
