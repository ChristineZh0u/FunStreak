import SwiftUI

extension AppModel {
    /// Why this habit cannot count for the group, or nil when it can (the join sheet's rule): a compatible schedule, not a
    /// Screen Time limit habit, and not the one already linked.
    func changeHabitProblem(_ s: SharedStreak, to habit: Habit.ID) -> String? {
        guard let h = self.habit(habit) else { return tr("This habit is gone.") }
        if mySharedMember(s)?.habitID == habit { return tr("Counts for this group now.") }
        return SharedStreakPeriods.isCompatible(h, s.goal) ? nil : tr("This habit has a different schedule. Make a new habit for this group.")
    }

    func mySharedMember(_ s: SharedStreak) -> SharedStreakMember? {
        s.members.last { $0.memberID == AppData.meID && $0.leftDay == nil }
    }

    /// From now on this group counts my check-ins from `habit` (one of mine; it may be in other groups too). Periods the group
    /// already finished stay as they were: the ledgers are settled first and a finished period is never judged again. Today
    /// and the open period follow the new habit. The old habit is kept (personal, or in its other groups).
    @discardableResult
    func changeMyHabit(_ id: UUID, to habit: Habit.ID) -> Bool {
        guard let s = sharedStreak(id), changeHabitProblem(s, to: habit) == nil else { return false }
        settleSharedLedgers()
        relinkSharedStreak(id, habit: habit)
        settleSharedLedgers()
        return mySharedMember(sharedStreak(id) ?? s)?.habitID == habit
    }

    /// "A new habit" for this group: made from the group's goal (name, emoji, schedule), then linked.
    @discardableResult
    func changeMyHabitToNew(_ id: UUID) -> Habit.ID? {
        guard let s = sharedStreak(id) else { return nil }
        let h = Habit(name: s.goal.name, emoji: s.goal.emoji, schedule: s.goal.schedule)
        upsertHabit(h)
        return changeMyHabit(id, to: h.id) ? h.id : nil
    }

    /// The line under the question: what happens, in plain words; and a warning when today would no longer count.
    func changeHabitMessage(_ s: SharedStreak, to name: String, newDoneToday: Bool) -> String {
        var text = tr("Your streak for this group will follow \(name). Past days already counted for the group stay.")
        if let old = mySharedMember(s).flatMap({ habit($0.habitID) }), isCheckedInToday(habit: old.id), !newDoneToday {
            text += " " + tr("\(old.name) is done today and \(name) is not yet: check in \(name) today so today still counts.")
        }
        return text
    }
}

/// Group page > "Change my habit": pick which of my own habits counts for this group (same rules as joining), or a new one.
struct ChangeMyHabitSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let streakID: UUID
    @State private var picked: Habit.ID?
    @State private var makeNew = false
    @State private var asking = false

    private var s: SharedStreak? { model.sharedStreak(streakID) }

    var body: some View {
        NavigationStack {
            if let s {
                let current = model.mySharedMember(s)?.habitID
                Form {
                    Section {
                        Text(tr("Your check-ins for \(s.goal.name) come from one of your own habits. A habit can count for more than one group."))
                            .font(.footnote).foregroundStyle(Theme.textSecondary)
                    }
                    .campfireRow()
                    Section {
                        ForEach(model.data.habits.filter { $0.screenLimit == nil }) { h in
                            let problem = model.changeHabitProblem(s, to: h.id)
                            Button {
                                guard problem == nil else { return }
                                picked = h.id; makeNew = false; asking = true
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(verbatim: "\(h.emoji) \(h.name)").foregroundStyle(problem == nil || h.id == current ? Theme.text : Theme.textSecondary)
                                        Spacer()
                                        if h.id == current { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                                    }
                                    let others = model.sharedStreaks(linkedTo: h.id).filter { $0.id != s.id }.map(\.goal.name)
                                    if let problem, h.id != current {
                                        Text(verbatim: problem).font(.caption).foregroundStyle(Theme.textSecondary)
                                    } else if !others.isEmpty {
                                        Text(tr("Also in \(ListFormatter.localizedString(byJoining: others)). One check-in counts for each."))
                                            .font(.caption).foregroundStyle(Theme.textSecondary)
                                    }
                                }
                            }
                            .disabled(problem != nil && h.id != current)
                            .accessibilityAddTraits(h.id == current ? .isSelected : [])
                            .accessibilityIdentifier("change-habit-\(h.name)")
                        }
                        Button { picked = nil; makeNew = true; asking = true } label: { Text(tr("A new habit")).foregroundStyle(Theme.text) }
                            .accessibilityIdentifier("change-habit-new")
                    } header: {
                        Text(tr("Count my check-ins from"))
                    } footer: {
                        Text(tr("The days are the group's, so a habit with another schedule can't count here. Screen Time limit habits stay personal."))
                    }
                    .campfireRow()
                }
                .campfireScreen()
                .navigationTitle(tr("Change my habit"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
                .alert(tr("Count \(name) for \(s.goal.name)?"), isPresented: $asking) {
                    Button(tr("Change")) {
                        if makeNew { model.changeMyHabitToNew(streakID) } else if let picked { model.changeMyHabit(streakID, to: picked) }
                        dismiss()
                    }
                    .accessibilityIdentifier("change-habit-confirm")
                    Button(tr("Cancel"), role: .cancel) {}
                } message: {
                    Text(verbatim: model.changeHabitMessage(s, to: name, newDoneToday: !makeNew && picked.map { model.isCheckedInToday(habit: $0) } == true))
                }
            }
        }
    }

    private var name: String {
        makeNew ? tr("a new habit") : (picked.flatMap { model.habit($0)?.name } ?? "")
    }
}
