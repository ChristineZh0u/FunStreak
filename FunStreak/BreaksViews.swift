import SwiftUI

/// A local day in the app's language, e.g. "Mar 14, 2026" / "2026年3月14日".
func dayText(_ day: LocalDay) -> String {
    day.start(in: .current).formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(L10n.current.locale))
}

/// The reason's word, in the app language.
func reasonText(_ r: ExceptionReason) -> String {
    switch r {
    case .vacation: tr("Vacation")
    case .emergency: tr("Emergency")
    case .sick: tr("Sick")
    case .other: tr("Other")
    }
}

/// The excused-day allowance, stated plainly: used, left, when the next day comes back, and what excused days are.
struct AllowanceSummary: View {
    let allowance: ExceptionRules.Allowance

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tr("Excused days: \(allowance.used) of 14 used in the last 90 days")).font(.subheadline)
            Text(tr("\(allowance.left) left")).font(.subheadline.weight(.semibold))
            if let refill = allowance.nextRefill {
                if allowance.refillCount > 1 {
                    // refillCount is always >= 2 here, so the plural wording is fixed.
                    Text(tr("\(String(allowance.refillCount)) days come back on \(dayText(refill))")).font(.caption).foregroundStyle(Theme.textSecondary)
                } else {
                    Text(tr("Next day comes back on \(dayText(refill))")).font(.caption).foregroundStyle(Theme.textSecondary)
                }
            } else {
                Text(tr("All 14 available.")).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Label(tr("Excused days keep your streak safe on vacation, emergencies or sick days. Each one comes back 90 days after you used it."),
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Planned breaks that are not over yet. Tapping one opens it to edit or cancel.
struct UpcomingBreaksList: View {
    @EnvironmentObject private var model: AppModel
    let habitID: Habit.ID
    @State private var editing: StreakException?

    var body: some View {
        let breaks = model.upcomingBreaks(habitID)
        Group {
            if breaks.isEmpty {
                Text(tr("No breaks planned.")).font(.callout).foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(breaks) { b in
                    Button { editing = b } label: { row(b) }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("break-\(dayText(b.startDay))")
                }
            }
        }
        .sheet(item: $editing) { b in EditBreakSheet(exception: b).environmentObject(model) }
    }

    private func row(_ b: StreakException) -> some View {
        let count = b.startDay.days(to: b.endDay) + 1
        return HStack {
            Text(verbatim: b.reason.icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: b.startDay == b.endDay ? dayText(b.startDay) : "\(dayText(b.startDay)) – \(dayText(b.endDay))")
                    .foregroundStyle(.primary)
                Text(tr("\(count) days")).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            if model.isHabitShared(habitID) { Text(verbatim: status(b.state)).font(.caption).foregroundStyle(Theme.textSecondary) }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
    }

    private func status(_ s: ExceptionState) -> String {
        switch s {
        case .approved: tr("Approved")
        case .pending: tr("Waiting for the others")
        case .declined: tr("Declined")
        }
    }
}

/// Edit a break's dates and reason, or cancel it. Days that already passed are locked.
struct EditBreakSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let exception: StreakException
    @State private var start = Date()
    @State private var end = Date()
    @State private var reason: ExceptionReason = .vacation
    @State private var message: String?
    @State private var confirmCancel = false

    private var started: Bool { exception.startDay < model.todayKey }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(tr("From"), selection: $start, displayedComponents: .date)
                        .disabled(started)
                    DatePicker(tr("To"), selection: $end, in: endRange, displayedComponents: .date)
                        .accessibilityIdentifier("edit-break-end")
                } footer: {
                    if started { Text(tr("Days that already passed can’t be changed.")) }
                }
                .campfireRow()
                Section {
                    Picker(tr("Reason"), selection: $reason) {
                        ForEach(ExceptionReason.allCases, id: \.self) { r in Text(verbatim: "\(r.icon)  \(reasonText(r))").tag(r) }
                    }
                }
                .campfireRow()
                if let message { Section { Text(verbatim: message).foregroundStyle(Theme.warn) }.campfireRow() }
            }
            .campfireScreen()
            .navigationTitle(tr("Edit break"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Close")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { save() }.accessibilityIdentifier("edit-break-save") }
                ToolbarItem(placement: .topBarTrailing) {
                    MoreMenu(identifier: "break-more") {
                        Button(tr("Cancel break"), systemImage: "calendar.badge.minus", role: .destructive) { confirmCancel = true }
                    }
                }
            }
            .confirmationDialog(tr("Cancel this break?"), isPresented: $confirmCancel, titleVisibility: .visible) {
                Button(tr("Cancel break"), role: .destructive) { cancel() }
            } message: {
                Text(started ? tr("Today and later days are freed. Days that already passed stay excused.")
                             : tr("All its days go back to your allowance."))
            }
            .onAppear {
                start = exception.startDay.start(in: .current)
                end = exception.endDay.start(in: .current)
                reason = exception.reason
            }
        }
    }

    /// The end picker can't go before today (or before the start), nor past the 14-day maximum.
    private var endRange: ClosedRange<Date> {
        let today = model.todayKey.start(in: .current)
        let from = max(start, today)
        let to = LocalDay(start, in: .current).adding(ExceptionRules.maxBreakLength - 1).start(in: .current)
        return from...max(from, to)
    }

    private func save() {
        let r = model.editBreak(exception.id, start: model.pickedDay(start), end: model.pickedDay(end), reason: reason)
        if case .denied(let why) = r { message = why } else { dismiss() }
    }

    private func cancel() {
        if case .denied(let why) = model.cancelBreak(exception.id) { message = why } else { dismiss() }
    }
}
