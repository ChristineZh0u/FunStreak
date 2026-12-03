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
        Section {
            Label(tr("Sleep habits and the Screen Time check are not available in this build."), systemImage: "moon.zzz")
                .font(.callout)
        } header: {
            Text(tr("Sleep"))
        }
        .campfireRow()
        #else
        Section {
            Toggle(tr("Sleep habit"), isOn: $draft.sleepOn)
            if draft.sleepOn {
                DatePicker(tr("Bedtime"), selection: time($draft.sleep.bedtimeMinutes), displayedComponents: .hourAndMinute)
                DatePicker(tr("Wake time"), selection: time($draft.sleep.wakeMinutes), displayedComponents: .hourAndMinute)
                if let rule = model.bedtimeRule(for: draft.habitID) {
                    Text(tr("Latest bedtime \(TimeText.minutes(rule.latest)), set by \(rule.group)"))
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Picker(tr("Phone use allowed after bedtime"), selection: $draft.sleep.thresholdMinutes) {
                    ForEach(SleepSettings.thresholdChoices, id: \.self) { Text(tr("\($0) min")).tag($0) }
                }
                // Pushed on the same navigation stack as the editor, never a second sheet.
                NavigationLink(tr("Choose apps to watch")) { ScreenTimeSetupView(draft: draft) }
                Text(chosenCount == 0 ? tr("No apps chosen yet") : tr("Chosen: \(chosenCount)"))
                    .font(.caption).foregroundStyle(Theme.textSecondary)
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
    @State private var authorized = false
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
                if authorized {
                    Text(tr("To count every app, choose All Apps & Websites.")).font(.callout)
                    Button { showPicker = true } label: {
                        Text(tr("Choose apps to watch")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        asking = true
                        Task {
                            authorized = await draft.requestAccess(using: model.screenTime)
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
        .onAppear { authorized = model.screenTime.isAuthorized }
    }
}
#endif
