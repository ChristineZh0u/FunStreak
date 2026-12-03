import SwiftUI

/// "Week 9 Together" / "Day 13 Together".
func togetherMoment(_ value: Int, _ unit: TodayViewModel.Unit) -> String {
    switch unit {
    case .day: return tr("Day \(value) Together")
    case .week: return tr("Week \(value) Together")
    case .month: return tr("Month \(value) Together")
    case .year: return tr("Year \(value) Together")
    }
}

/// The shared streak's own screen, in four labelled blocks so "our streak", "my streak", "my progress" and "others'
/// progress" are never mixed up (plan §7.4). Campfire assets used directly (shortcut: switch to Theme once merged).
struct SharedStreakDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let streakID: UUID
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if let s = model.sharedStreak(streakID) {
                content(s, model.sharedStatus(s))
            } else {
                ContentUnavailableView(tr("Not found"), systemImage: "questionmark")
            }
        }
        .background(Color("PageBackground").ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) { SharedCompletionBanner() }
    }

    private func content(_ s: SharedStreak, _ st: SharedStreakStatus) -> some View {
        let card = TodayViewModel.sharedCard(s, st)
        let mine = s.members.last { $0.memberID == AppData.meID && $0.leftDay == nil }
        let myRow = st.currentPeriod?.progress.first { $0.memberID == AppData.meID }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                block(tr("Together")) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "\(s.goal.emoji) \(st.current)").font(.system(size: 44, weight: .heavy, design: .rounded))
                            .foregroundStyle(Color("WarmBrown"))
                        Text(verbatim: togetherPhrase(st.current, card.unit).replacingOccurrences(of: "\(st.current) ", with: ""))
                            .font(.headline).foregroundStyle(Color("WarmBrown"))
                    }
                    Text(tr("Best together: \(st.best)")).font(.subheadline).foregroundStyle(Color("WarmSecondary"))
                    Text(tr("Goal: \(s.goal.schedule.summary)")).font(.subheadline).foregroundStyle(Color("WarmSecondary"))
                    if let p = st.currentPeriod?.period, p.start != p.end {
                        Text(verbatim: dates(p)).font(.caption).foregroundStyle(Color("WarmSecondary"))
                    }
                    if let note = stateNote(st.state) {
                        Text(verbatim: note).font(.subheadline.weight(.semibold)).foregroundStyle(Color("WarmBrown"))
                    }
                }
                if let mine {
                    block(tr("Your own streak")) {
                        Text(verbatim: streakPhrase(model.current(habit: mine.habitID), card.unit)).font(.headline)
                        Text(verbatim: bestPhrase(model.best(habit: mine.habitID), card.unit)).font(.subheadline)
                            .foregroundStyle(Color("WarmSecondary"))
                    }
                    block(tr("Your progress")) {
                        HStack {
                            if let myRow {
                                Text(verbatim: myRow.state == .joining ? tr("Joining") : "\(myRow.done)/\(myRow.target)")
                                    .font(.title3.monospacedDigit().weight(.semibold))
                            }
                            Spacer()
                            let doneToday = model.isCheckedInToday(habit: mine.habitID, member: AppData.meID)
                            Button(doneToday ? tr("Completed") : tr("Complete")) { model.toggleToday(habit: mine.habitID) }
                                .buttonStyle(.borderedProminent).tint(Color("WarmGreenText"))
                                .accessibilityIdentifier("shared-checkin")
                        }
                    }
                }
                block(tr("Everyone")) {
                    ForEach(card.lines) { line in
                        HStack {
                            Text(verbatim: line.isMe ? tr("Me") : line.name)
                            Spacer()
                            Text(verbatim: lineText(line.kind)).monospacedDigit()
                                .foregroundStyle(line.met ? Color("WarmGreenText") : Color("WarmSecondary"))
                        }
                    }
                    if let total = card.total {
                        Text(tr("\(total.done) / \(total.target) check-ins")).font(.caption).foregroundStyle(Color("WarmSecondary"))
                    }
                }
                let runs = model.sharedRules.effectiveLedger(s).suffix(5).reversed()
                if !runs.isEmpty {
                    block(tr("Past periods")) {
                        ForEach(Array(runs.enumerated()), id: \.offset) { _, r in
                            HStack {
                                Text(verbatim: outcomeWord(r.outcome))
                                Spacer()
                                Text(verbatim: "×\(r.count)").monospacedDigit().foregroundStyle(Color("WarmSecondary"))
                            }
                            .font(.subheadline)
                        }
                    }
                }
                if s.members.allSatisfy({ $0.memberID == AppData.meID }) {
                    Button(tr("Delete shared streak"), role: .destructive) { confirmDelete = true }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 18).fill(Color("Cream")))
                }
            }
            .padding()
        }
        .navigationTitle(s.goal.name)
        .alert(SharingTexts.deleteQuestion(s.goal.name), isPresented: $confirmDelete) {
            Button(SharingTexts.yes, role: .destructive) { model.deleteSharedStreak(streakID); dismiss() }
            Button(SharingTexts.no, role: .cancel) {}
        } message: {
            Text(tr("Your own habit and streak stay."))
        }
    }

    private func block(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.caption.weight(.semibold)).foregroundStyle(Color("WarmSecondary")).textCase(.uppercase)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color("Cream")))
    }

    private func dates(_ p: SharedStreakPeriod) -> String {
        let f = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale)
        return "\(p.start.start(in: model.timeZone).formatted(f)) – \(p.end.start(in: model.timeZone).formatted(f))"
    }

    private func stateNote(_ state: SharedStreakState) -> String? {
        switch state {
        case .waiting: tr("Waiting for others to join")
        case .paused: tr("Paused this time")
        case .broken(let lost): tr("Lost a run of \(lost). New period, new start.")
        case .unsupported: tr("Update the app to see this shared streak.")
        case .ended: tr("This shared streak has ended.")
        case .active: nil
        }
    }

    private func lineText(_ k: TodayViewModel.SharedLine.Kind) -> String {
        switch k {
        case .progress(let done, let target): "\(done)/\(target)"
        case .joining: tr("Joining")
        case .excused: tr("Excused")
        case .away: tr("Away")
        }
    }

    private func outcomeWord(_ o: SharedPeriodOutcome) -> String {
        switch o {
        case .succeeded: tr("Done together")
        case .broken: tr("Missed")
        case .paused: tr("Paused")
        case .waiting: tr("Waiting")
        }
    }
}

/// "2/3 -> 3/3 ✓  🔥 Week 9 Together", shown briefly after my check-in completes a shared goal.
struct SharedCompletionBanner: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let c = model.sharedCompletion {
                VStack(spacing: 2) {
                    Text(verbatim: "\(c.myBefore)/\(c.target) → \(c.myAfter)/\(c.target) ✓   🔥 \(togetherMoment(c.count, c.unit))")
                        .font(c.newBest ? .headline : .subheadline.weight(.semibold))
                    if c.newBest { Text(tr("New best together!")).font(.subheadline.weight(.heavy)) }
                }
                .foregroundStyle(Color("WarmBrown"))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(Color("DoneRow")))
                .overlay(Capsule().stroke(Color("FlameOrange"), lineWidth: c.newBest ? 2 : 0))
                .padding(.top, 6)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .sensoryFeedback(c.newBest ? .impact(weight: .heavy) : .success, trigger: c.id)
                .accessibilityAddTraits(.updatesFrequently)
                .task(id: c.count) {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    withAnimation(reduceMotion ? nil : .easeOut) { model.sharedCompletion = nil }
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: model.sharedCompletion)
    }
}
