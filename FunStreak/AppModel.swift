import Foundation



final class AppModel: ObservableObject {
    @Published private(set) var data: AppData
    private let repository: FunStreakRepository
    private let calculator: StreakCalculator

    init(repository: FunStreakRepository = JSONFileRepository.default,
         calculator: StreakCalculator = StreakCalculator()) {
        self.repository = repository
        self.calculator = calculator
        self.data = (try? repository.load()) ?? AppData()
    }

    private func commit(_ change: (inout AppData) -> Void) {
        change(&data)
        try? repository.save(data)
    }

    var today: Date { calculator.calendar.startOfDay(for: Date()) }

    // MARK: Habits

    func addHabit(name: String, emoji: String) {
        commit { $0.habits.append(Habit(name: name, emoji: emoji)) }
    }

    func updateHabit(_ habit: Habit) {
        commit { d in
            if let i = d.habits.firstIndex(where: { $0.id == habit.id }) { d.habits[i] = habit }
        }
    }

    func deleteHabit(_ id: Habit.ID) {
        commit { d in
            d.habits.removeAll { $0.id == id }
            d.groups.removeAll { $0.habitID == id }
            d.checkIns.removeAll { $0.habitID == id }
        }
    }

    func habit(_ id: Habit.ID) -> Habit? { data.habits.first { $0.id == id } }

    // MARK: Check-ins

    private func dates(habit: Habit.ID, member: Member.ID) -> [Date] {
        data.checkIns.filter { $0.habitID == habit && $0.memberID == member }.map(\.day)
    }

    func isCheckedInToday(habit: Habit.ID, member: Member.ID = AppData.meID) -> Bool {
        calculator.isCheckedIn(checkIns: dates(habit: habit, member: member), on: today)
    }

    func current(habit: Habit.ID, member: Member.ID = AppData.meID) -> Int {
        calculator.currentStreak(checkIns: dates(habit: habit, member: member), today: today)
    }

    func best(habit: Habit.ID, member: Member.ID = AppData.meID) -> Int {
        calculator.bestStreak(checkIns: dates(habit: habit, member: member))
    }

    /// Check in for today, or undo today's check-in.
    func toggleToday(habit: Habit.ID, member: Member.ID = AppData.meID) {
        let day = today
        commit { d in
            let entry = CheckIn(habitID: habit, memberID: member, day: day)
            if d.checkIns.contains(entry) { d.checkIns.removeAll { $0 == entry } }
            else { d.checkIns.append(entry) }
        }
    }

    // MARK: Groups

    func addGroup(name: String, habitID: Habit.ID, memberNames: [String]) {
        let others = memberNames.map { Member(name: $0) }
        commit { $0.groups.append(FriendGroup(name: name, habitID: habitID, members: [AppData.me] + others)) }
    }

    func deleteGroup(_ id: FriendGroup.ID) {
        commit { $0.groups.removeAll { $0.id == id } }
    }

    func group(_ id: FriendGroup.ID) -> FriendGroup? { data.groups.first { $0.id == id } }

    struct Standing: Identifiable {
        let member: Member
        let current: Int
        let best: Int
        let doneToday: Bool
        var id: Member.ID { member.id }
    }

    /// Members sorted by current streak, then best streak, then name.
    func leaderboard(_ group: FriendGroup) -> [Standing] {
        group.members.map {
            Standing(member: $0,
                     current: current(habit: group.habitID, member: $0.id),
                     best: best(habit: group.habitID, member: $0.id),
                     doneToday: isCheckedInToday(habit: group.habitID, member: $0.id))
        }
        .sorted { ($0.current, $0.best, $1.member.name) > ($1.current, $1.best, $0.member.name) }
    }
}
