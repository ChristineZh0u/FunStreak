import SwiftUI

/// The "did you forget to tap in?" sheet, shown once per open when some habit missed yesterday (rule 2).
/// One row per missed habit. Each row: yes (backfill), no (accept the loss), or — if a group locked the day — only OK.
/// A third choice, "Request an exception", opens a chooser (vacation / emergency / sick / other) for that day.
/// "You lost your N day/week/month/year streak. Did you forget to tap in?", unit by the habit's period.
func lostStreakLine(_ p: AppModel.MissedPrompt) -> String {
    switch p.period {
    case .week: return tr("You lost your \(p.lostStreak) week streak. Did you forget to tap in?")
    case .month: return tr("You lost your \(p.lostStreak) month streak. Did you forget to tap in?")
    case .year: return tr("You lost your \(p.lostStreak) year streak. Did you forget to tap in?")
    case nil: return tr("You lost your \(p.lostStreak) day streak. Did you forget to tap in?")
    }
}

struct MissedDaySheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let prompts: [AppModel.MissedPrompt]
    /// Rows the person has answered this open, so they disappear from the list.
    @State private var answered = Set<UUID>()
    /// The row whose exception chooser is open.
    @State private var requesting: AppModel.MissedPrompt?

    private var remaining: [AppModel.MissedPrompt] { prompts.filter { !answered.contains($0.id) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(tr("Did you forget to tap in?")).font(.headline)
                }
                ForEach(remaining) { p in
                    row(p)
                }
            }
            .navigationTitle(Text(verbatim: "🔥"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Not now")) { dismiss() } }
            }
            .onChange(of: remaining.isEmpty) { _, empty in if empty { dismiss() } }
            .sheet(item: $requesting) { p in
                ExceptionChooserSheet(prompt: p) { answered.insert(p.id) }
                    .environmentObject(model)
            }
        }
    }

    @ViewBuilder private func row(_ p: AppModel.MissedPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: p.emoji).font(.largeTitle)
                VStack(alignment: .leading) {
                    Text(verbatim: p.name).font(.headline)
                    // Plural-aware, unit follows the schedule's period.
                    Text(verbatim: lostStreakLine(p)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if p.awayDays > 1 {
                Text(tr("You were away \(p.awayDays) days. Your streak started over."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if p.lockedInGroup {
                Text(tr("This day is already locked in the group.")).font(.caption).foregroundStyle(.secondary)
                Button(tr("OK")) { model.recordMissedDayLoss(habit: p.habitID, day: p.day); answered.insert(p.id) }
                    .buttonStyle(.bordered)
            } else {
                HStack {
                    Button(tr("No, I missed it")) { model.recordMissedDayLoss(habit: p.habitID, day: p.day); answered.insert(p.id) }
                        .buttonStyle(.bordered)
                    Button(tr("Yes, I did it")) { model.backfillMissedDay(habit: p.habitID, day: p.day); answered.insert(p.id) }
                        .buttonStyle(.borderedProminent)
                }
                Button(tr("Request an exception")) { requesting = p }
                    .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Picks a reason (vacation / emergency / sick / other) and an optional note, then requests an exception for the
/// missed day. For a personal habit it is granted at once; for a group habit it becomes a request the group answers.
struct ExceptionChooserSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let prompt: AppModel.MissedPrompt
    /// Called when the request was recorded, so the parent row can disappear.
    let onDone: () -> Void

    @State private var reason: ExceptionReason = .vacation
    @State private var note = ""
    @State private var shareNote = false
    @State private var message: String?

    private var isShared: Bool { model.isHabitShared(prompt.habitID) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tr("Reason"), selection: $reason) {
                        ForEach(ExceptionReason.allCases, id: \.self) { r in
                            Text(verbatim: "\(r.icon)  \(reasonText(r))").tag(r)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section {
                    TextField(tr("Note (optional)"), text: $note, axis: .vertical)
                        .onChange(of: note) { _, v in if v.count > 80 { note = String(v.prefix(80)) } }
                    if isShared {
                        Toggle(tr("Share this note with the group"), isOn: $shareNote)
                    }
                } footer: {
                    if isShared {
                        Text(tr("The group sees only the reason unless you share the note."))
                    } else {
                        let usage = model.excusedUsage(prompt.habitID)
                        Text(tr("\(usage.used) of 14 used"))
                    }
                }
                if let message { Section { Text(verbatim: message).foregroundStyle(.secondary) } }
            }
            .navigationTitle(Text(tr("Request an exception")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Request")) { submit() }
                }
            }
        }
    }

    private func submit() {
        let result = model.requestException(habit: prompt.habitID, day: prompt.day, reason: reason,
                                            note: note, shareNote: shareNote)
        switch result {
        case .granted, .autoApproved:
            onDone(); dismiss()
        case .requested:
            onDone(); dismiss()
        case .denied(let why):
            message = why
        }
    }

    private func reasonText(_ r: ExceptionReason) -> String {
        switch r {
        case .vacation: tr("Vacation")
        case .emergency: tr("Emergency")
        case .sick: tr("Sick")
        case .other: tr("Other")
        }
    }
}
