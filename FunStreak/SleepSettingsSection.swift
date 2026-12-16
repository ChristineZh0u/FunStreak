#if !NO_SCREEN_TIME
import FamilyControls
#endif
import SwiftUI

/// Form section in the habit editor for a Sleep habit.
struct SleepSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var draft: HabitEditorState

    private var chosenCount: Int {
        draft.selection.applicationTokens.count + draft.selection.categoryTokens.count + draft.selection.webDomainTokens.count
    }

    var body: some View {
        #if NO_SCREEN_TIME
        EmptyView()                              // not shown in this build (HabitsView leaves the section out)
        #else
        Section {
            Toggle(tr("Sleep habit"), isOn: $draft.sleepOn)
                .onChange(of: draft.sleepOn) { _, on in if on { draft.limitOn = false } }
            if draft.sleepOn {
                DatePicker(tr("Bedtime"), selection: time($draft.sleep.bedtimeMinutes), displayedComponents: .hourAndMinute)
                DatePicker(tr("Wake time"), selection: time($draft.sleep.wakeMinutes), displayedComponents: .hourAndMinute)
                Picker(tr("Phone use allowed after bedtime"), selection: $draft.sleep.thresholdMinutes) {
                    ForEach(SleepSettings.thresholdChoices, id: \.self) { Text(tr("\($0) min")).tag($0) }
                }
                // Pushed on the same navigation stack as the editor, never a second sheet.
                NavigationLink(tr("Choose apps to watch")) { ScreenTimeSetupView(draft: draft) }
                Text(chosenCount == 0 ? tr("No apps chosen yet") : tr("Chosen: \(chosenCount)"))
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                if !model.screenTime.isAuthorized {
                    Text(tr("Screen Time access is off, so the phone check is not running. Your bedtime tap still counts."))
                        .font(.caption).foregroundStyle(Theme.warn)
                }
                ScreenTimeCheckRow(draft: draft, limitMinutes: draft.sleep.thresholdMinutes)
            }
        } header: {
            Text(tr("Sleep"))
        } footer: {
            if draft.sleepOn { Text(tr("Your bedtime tap counts in the morning, after your wake time. In a shared streak, open the app in the morning so your night counts for the group.")) }
        }
        .campfireRow()
        #endif
    }

    /// DatePicker works with dates; the settings store minutes after midnight.
    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60,
                                  second: 0, of: Date())!
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    }
}

/// Form section for a Screen Time limit habit: picked apps together may be used up to the limit each day (4 AM to 4 AM).
struct ScreenLimitSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var draft: HabitEditorState
    /// A habit in a shared streak cannot become a limit habit (limit habits are personal). One that already is can switch it off.
    var locked = false

    private var chosenCount: Int {
        draft.selection.applicationTokens.count + draft.selection.categoryTokens.count + draft.selection.webDomainTokens.count
    }

    var body: some View {
        Section {
            Toggle(tr("Screen Time limit"), isOn: $draft.limitOn)
                .onChange(of: draft.limitOn) { _, on in if on { draft.sleepOn = false } }
                .disabled(locked)
                .accessibilityIdentifier("screen-limit-toggle")
            if locked {
                Text(tr("A habit in a shared streak can't be a Screen Time limit habit.")).font(.caption).foregroundStyle(Theme.textSecondary)
            }
            if draft.limitOn {
                Picker(tr("Daily limit"), selection: $draft.limit.limitMinutes) {
                    ForEach(ScreenLimitSettings.choices, id: \.self) { Text(tr("\($0) min")).tag($0) }
                }
                NavigationLink(tr("Choose apps that count")) { ScreenTimeSetupView(draft: draft, mode: .limit) }
                Text(chosenCount == 0 ? tr("No apps chosen yet") : tr("Chosen: \(chosenCount)"))
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                if !model.screenTime.isAuthorized {
                    Text(tr("Screen Time access is off, so the limit is paused. Days are not counted until it is on."))
                        .font(.caption).foregroundStyle(Theme.warn)
                }
                ScreenTimeCheckRow(draft: draft, limitMinutes: draft.limit.limitMinutes)
            }
        } header: {
            Text(tr("Screen Time"))
        } footer: {
            if draft.limitOn {
                Text(tr("Over your limit in a day (4 AM to 4 AM), the day does not count. At or under it, it counts by itself. No tap needed."))
            }
        }
        .campfireRow()
    }
}

/// Whether the habit's Screen Time check runs (or the exact reason it does not), and "Test the alert" to check it on the phone.
struct ScreenTimeCheckRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var draft: HabitEditorState
    let limitMinutes: Int
    @State private var testNote: String?
    /// Read from iOS when the editor opens (the saved habit's check); the rest follows the draft.
    @State private var registered = false

    var body: some View {
        let chosen = draft.selection.applicationTokens.count + draft.selection.categoryTokens.count + draft.selection.webDomainTokens.count
        let status = ScreenTimeArm.status(authorized: model.screenTime.isAuthorized, chosen: chosen, registered: registered, limitMinutes: limitMinutes)
        Text(verbatim: ScreenTimeArm.text(status))
            .font(.caption).foregroundStyle(isOn(status) ? Theme.textSecondary : Theme.warn)
            .accessibilityIdentifier("screen-time-status")
            .onAppear { registered = model.screenTimeRegistered(habitID: draft.habitID, limit: draft.limitOn) }
        if model.screenTime.isAuthorized, chosen > 0 {
            Button(tr("Test the alert")) {
                testNote = model.startScreenTimeTest(habitID: draft.habitID, selection: draft.selection)
                    ?? tr("Now use one of the chosen apps for 1 minute. A test alert should arrive within 15 minutes.")
            }
            .accessibilityIdentifier("screen-time-test")
            if let testNote { Text(verbatim: testNote).font(.caption).foregroundStyle(Theme.textSecondary) }
        }
    }

    private func isOn(_ s: ScreenTimeArm.Status) -> Bool { if case .on = s { return true } else { return false } }
}

#if !NO_SCREEN_TIME
/// Explains what Screen Time is used for, asks for access, then opens Apple's app picker.
/// It is a pushed page, so Apple's access prompt and picker have nothing to tear down.
struct ScreenTimeSetupView: View {
    enum Mode { case sleep, limit }
    @EnvironmentObject private var model: AppModel
    @ObservedObject var draft: HabitEditorState
    var mode: Mode = .sleep
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorized = false
    @State private var denied = false
    @State private var asking = false
    @State private var showPicker = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: mode == .sleep ? "📱🌙" : "📱⏳").font(.system(size: 60))
                Text(mode == .sleep ? tr("Did you really put the phone down?") : tr("Keep screen time under your limit")).font(.title2.bold())
                Text(mode == .sleep ? tr("Fun Streak can check whether you used your phone after bedtime. If you did, the night does not count.")
                                    : tr("Fun Streak can check whether the apps you pick were used for more than your daily limit. If they were, the day does not count."))
                Label(tr("Fun Streak only learns that your phone was used past your limit. It never sees which apps, websites or messages."),
                      systemImage: "lock.shield")
                Label(tr("Nothing leaves your iPhone."), systemImage: "iphone")
                Text(tr("Why we ask")).font(.headline)
                Text(mode == .sleep
                     ? tr("Screen Time is used only for a sleep habit, and we ask only now, because you are setting one up. If you say no, the habit still works: your bedtime tap counts and the phone check is left out. You can change this any time in the Settings app.")
                     : tr("Screen Time is used only for this limit, and we ask only now, because you are setting it up. Without access the habit is paused: days are not counted, and nothing breaks. You can change this any time in the Settings app."))
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                if authorized {
                    Text(mode == .sleep ? tr("To count every app, choose All Apps & Websites.")
                                        : tr("Tick what counts. To leave an app out, open its category and untick it.")).font(.callout)
                    Button { showPicker = true } label: {
                        Text(mode == .sleep ? tr("Choose apps to watch") : tr("Choose apps that count")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else if denied {
                    // iOS asks only once. After a no, or when access was turned off later, the only way back is the Settings app.
                    Text(tr("Screen Time access is off for Fun Streak. Turn it on in the Settings app to use the phone check.")).font(.callout)
                        .foregroundStyle(Theme.warn)
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Text(tr("Open Settings")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("screentime-open-settings")
                } else {
                    Button {
                        asking = true
                        Task {
                            authorized = await draft.requestAccess(using: model.screenTime)
                            denied = model.screenTime.isDenied
                            asking = false
                            if authorized { showPicker = true }
                        }
                    } label: {
                        Text(tr("Allow Screen Time access")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(asking)
                }
                if let problem = draft.problem {
                    Text(problem).font(.callout).foregroundStyle(Theme.danger)
                }
            }
            .padding()
        }
        .campfireScreen()
        .navigationTitle(tr("Screen Time check"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PickerFor(mode: mode, isPresented: $showPicker, selection: $draft.selection))
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }      // back from the Settings app
    }

    private func refresh() {
        authorized = model.screenTime.isAuthorized
        denied = model.screenTime.isDenied
    }
}

/// Apple's app picker. For a limit habit it says what to tick (Apple has no "all apps except" choice, so leaving an app out
/// means unticking it inside a ticked category).
private struct PickerFor: ViewModifier {
    let mode: ScreenTimeSetupView.Mode
    @Binding var isPresented: Bool
    @Binding var selection: FamilyActivitySelection

    func body(content: Content) -> some View {
        switch mode {
        case .sleep:
            content.familyActivityPicker(isPresented: $isPresented, selection: $selection)
        case .limit:
            content.familyActivityPicker(headerText: tr("Tick what counts. To leave an app out, open its category and untick it."),
                                         footerText: tr("Fun Streak never learns which apps you pick or how long you use them."),
                                         isPresented: $isPresented, selection: $selection)
        }
    }
}
#endif
