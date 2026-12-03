import SwiftUI

/// What one day of one habit looks like in the read-only month view. A lookup of what is stored, no streak maths.
enum DayMark: Hashable {
    case done, excused, saved, missed
    case open        // today, or a times-per-period day with no tick (nothing was owed that day)
    case notDue      // the schedule did not ask for this day
    case none        // before the habit started, or in the future
}

enum HistoryRules {
    /// The mark for one day. `done`, `saved` and `excused` come from what is stored; a due past day with none of those
    /// is `missed`. A times-per-period habit owes no single day, so an unticked day there is `open`, never missed.
    static func mark(day: LocalDay, today: LocalDay, firstDay: LocalDay?, done: Set<LocalDay>, saved: Set<LocalDay>,
                     excused: Set<LocalDay>, schedule: Schedule) -> DayMark {
        if day > today { return .none }
        if done.contains(day) { return .done }
        if saved.contains(day) { return .saved }
        if excused.contains(day) { return .excused }
        guard let firstDay, day >= firstDay else { return .none }
        if day == today { return .open }
        if case .timesPerPeriod = schedule { return .open }
        return schedule.isDue(day) ? .missed : .notDue
    }

    /// The days of a month, padded at the front so the first falls under its weekday column.
    static func grid(year: Int, month: Int, firstWeekday: Int) -> [LocalDay?] {
        let first = LocalDay(year: year, month: month, day: 1)
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        let count = c.range(of: .day, in: .month, for: first.start(in: c.timeZone))?.count ?? 30
        let lead = (first.weekday - firstWeekday + 7) % 7
        return Array(repeating: nil, count: lead) + (0..<count).map { first.adding($0) }
    }
}

extension AppModel {
    /// The month view's marks for one habit (my own days).
    func historyMarks(habit id: Habit.ID, days: [LocalDay]) -> [LocalDay: DayMark] {
        guard let h = habit(id) else { return [:] }
        let isSleep = h.sleep != nil
        let today = dayKey(for: id, sleep: isSleep)
        let done = successDays(habit: id, sleep: isSleep)
        let saved = Set(data.savedDays[id.uuidString] ?? [])
        let excused = ExceptionRules.excusedDays(data.exceptions, habit: id)
        let first = data.results.filter { $0.habitID == id && $0.memberID == AppData.meID }.map(\.day).min()
        return Dictionary(uniqueKeysWithValues: days.map {
            ($0, HistoryRules.mark(day: $0, today: today, firstDay: first, done: done, saved: saved, excused: excused, schedule: h.schedule))
        })
    }

    /// True when the "did you forget?" sheet has something to ask (the red dot on the calendar button).
    var hasPendingMissedDay: Bool { !missedPrompts().isEmpty }
}

/// A simple read-only month of one habit: done, excused, saved and missed days. Used by the calendar button on Today
/// and by the History tab.
struct HistoryMonthView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.locale) private var locale
    @State private var habitID: Habit.ID?
    @State private var month: LocalDay = LocalDay(Date())

    var body: some View {
        let habits = model.data.habits
        if habits.isEmpty {
            ContentUnavailableView(tr("No habits yet"), systemImage: "calendar",
                                   description: Text(tr("Pick one thing you want to do consistently.")))
        } else {
            let selected = habitID.flatMap { id in habits.first { $0.id == id } } ?? habits[0]
            let cells = HistoryRules.grid(year: month.year, month: month.month, firstWeekday: model.calendar.firstWeekday)
            let marks = model.historyMarks(habit: selected.id, days: cells.compactMap { $0 })
            ScrollView {
                VStack(spacing: 16) {
                    Picker(tr("Habit"), selection: Binding(get: { selected.id }, set: { habitID = $0 })) {
                        ForEach(habits) { Text(verbatim: "\($0.emoji) \($0.name)").tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    .tint(Color("WarmBrown"))
                    HStack {
                        Button { month = shift(-1) } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel(tr("Previous month"))
                        Spacer()
                        Text(monthTitle).font(.headline).foregroundStyle(Color("WarmBrown"))
                        Spacer()
                        Button { month = shift(1) } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel(tr("Next month"))
                    }
                    .tint(Color("WarmBrown"))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                        ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { Text(verbatim: $0.element).font(.caption2).foregroundStyle(Color("WarmSecondary")) }
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                            if let day { cell(day, marks[day] ?? .none) } else { Color.clear.frame(height: 38) }
                        }
                    }
                    legend
                }
                .padding()
            }
            .background(Color("Cream"))
        }
    }

    private func cell(_ day: LocalDay, _ mark: DayMark) -> some View {
        let (fill, text): (Color, String) = switch mark {
        case .done: (Color("WarmGreen"), "✓")
        case .excused: (Color.blue.opacity(0.25), "🌴")
        case .saved: (Color.cyan.opacity(0.3), "🧊")
        case .missed: (Color.red.opacity(0.18), "✗")
        case .open, .notDue, .none: (Color("CreamRow"), "")
        }
        return VStack(spacing: 0) {
            Text(verbatim: "\(day.day)").font(.caption2).foregroundStyle(mark == .done ? .white : Color("WarmSecondary"))
            Text(verbatim: text).font(.caption2).foregroundStyle(mark == .done ? .white : Color("WarmBrown"))
        }
        .frame(maxWidth: .infinity, minHeight: 38)
        .background(RoundedRectangle(cornerRadius: 8).fill(fill))
        .opacity(mark == .none ? 0.45 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(day.day), \(label(mark))"))
    }

    private var legend: some View {
        HStack(spacing: 12) {
            ForEach([DayMark.done, .excused, .saved, .missed], id: \.self) { m in
                Text(verbatim: label(m)).font(.caption).foregroundStyle(Color("WarmSecondary"))
            }
        }
    }

    private func label(_ m: DayMark) -> String {
        switch m {
        case .done: "✓ " + tr("Done")
        case .excused: "🌴 " + tr("Excused")
        case .saved: "🧊 " + tr("Saved")
        case .missed: "✗ " + tr("Missed")
        case .open, .notDue, .none: tr("Not yet")
        }
    }

    private var monthTitle: String {
        let date = month.start(in: model.timeZone)
        return date.formatted(.dateTime.month(.wide).year().locale(locale))
    }

    private var weekdaySymbols: [String] {
        var c = Calendar(identifier: .gregorian)
        c.locale = locale
        let s = c.veryShortStandaloneWeekdaySymbols
        let start = model.calendar.firstWeekday - 1
        return Array(s[start...] + s[..<start])
    }

    private func shift(_ by: Int) -> LocalDay {
        var m = month.month + by, y = month.year
        if m < 1 { m = 12; y -= 1 } else if m > 12 { m = 1; y += 1 }
        return LocalDay(year: y, month: m, day: 1)
    }
}

/// The History tab: the month view under a title.
struct HistoryView: View {
    var body: some View {
        NavigationStack {
            HistoryMonthView()
                .navigationTitle(tr("History"))
        }
    }
}
