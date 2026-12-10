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
            }
        } header: {
            Text(tr("Sleep"))
        } footer: {
            if draft.sleepOn { Text(tr("Your bedtime tap counts in the morning, after your wake time.")) }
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

#if !NO_SCREEN_TIME
/// Explains what Screen Time is used for, asks for access, then opens Apple's app picker.
/// It is a pushed page, so Apple's access prompt and picker have nothing to tear down.
struct ScreenTimeSetupView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var draft: HabitEditorState
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorized = false
    @State private var denied = false
    @State private var asking = false
    @State private var showPicker = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: "📱🌙").font(.system(size: 60))
                Text(tr("Did you really put the phone down?")).font(.title2.bold())
                Text(tr("Fun Streak can check whether you used your phone after bedtime. If you did, the night does not count."))
                Label(tr("Fun Streak only learns that your phone was used past your limit. It never sees which apps, websites or messages."),
                      systemImage: "lock.shield")
                Label(tr("Nothing leaves your iPhone."), systemImage: "iphone")
                Text(tr("Why we ask")).font(.headline)
                Text(tr("Screen Time is used only for a sleep habit, and we ask only now, because you are setting one up. If you say no, the habit still works: your bedtime tap counts and the phone check is left out. You can change this any time in the Settings app."))
                    .font(.callout).foregroundStyle(Theme.textSecondary)
                if authorized {
                    Text(tr("To count every app, choose All Apps & Websites.")).font(.callout)
                    Button { showPicker = true } label: {
                        Text(tr("Choose apps to watch")).frame(maxWidth: .infinity)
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
        .familyActivityPicker(isPresented: $showPicker, selection: $draft.selection)
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh() } }      // back from the Settings app
    }

    private func refresh() {
        authorized = model.screenTime.isAuthorized
        denied = model.screenTime.isDenied
    }
}
#endif
