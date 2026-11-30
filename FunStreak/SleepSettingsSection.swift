import FamilyControls
import SwiftUI

/// Form section in the habit editor for a Sleep habit.
struct SleepSection: View {
    @Binding var enabled: Bool
    @Binding var settings: SleepSettings
    @Binding var selection: FamilyActivitySelection
    @State private var showSetup = false

    private var chosenCount: Int {
        selection.applicationTokens.count + selection.categoryTokens.count + selection.webDomainTokens.count
    }

    var body: some View {
        Section {
            Toggle(tr("Sleep habit"), isOn: $enabled)
            if enabled {
                DatePicker(tr("Bedtime"), selection: time($settings.bedtimeMinutes), displayedComponents: .hourAndMinute)
                DatePicker(tr("Wake time"), selection: time($settings.wakeMinutes), displayedComponents: .hourAndMinute)
                Picker(tr("Phone use allowed after bedtime"), selection: $settings.thresholdMinutes) {
                    ForEach(SleepSettings.thresholdChoices, id: \.self) { Text(tr("\($0) min")).tag($0) }
                }
                Button(tr("Choose apps to watch")) { showSetup = true }
                Text(chosenCount == 0 ? tr("No apps chosen yet") : tr("Chosen: \(chosenCount)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text(tr("Sleep"))
        } footer: {
            if enabled { Text(tr("Your bedtime tap counts in the morning, after your wake time.")) }
        }
        .sheet(isPresented: $showSetup) { ScreenTimeSetupView(selection: $selection) }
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

/// Explains what Screen Time is used for, asks for access, then lets the user pick apps.
struct ScreenTimeSetupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: FamilyActivitySelection
    @State private var authorized = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if authorized { picker } else { explainer }
            }
            .navigationTitle(tr("Screen Time check"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } }
            }
            .onAppear { authorized = model.screenTime.isAuthorized }
        }
    }

    private var explainer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: "📱🌙").font(.system(size: 60))
                Text(tr("Did you really put the phone down?")).font(.title2.bold())
                Text(tr("Fun Streak can check whether you used your phone after bedtime. If you did, the night does not count."))
                Label(tr("Fun Streak only learns that your phone was used past your limit. It never sees which apps, websites or messages."),
                      systemImage: "lock.shield")
                Label(tr("Nothing leaves your iPhone."), systemImage: "iphone")
                Button {
                    Task {
                        do {
                            try await model.screenTime.requestAuthorization()
                            authorized = model.screenTime.isAuthorized
                        } catch {
                            problem = tr("Screen Time access was not granted. It needs a real iPhone, and you can change it in the Settings app.")
                        }
                    }
                } label: {
                    Text(tr("Allow Screen Time access")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            }
            .padding()
        }
    }

    private var picker: some View {
        VStack(spacing: 0) {
            Text(tr("To count every app, choose All Apps & Websites."))
                .font(.callout).padding()
            FamilyActivityPicker(selection: $selection)
        }
    }
}
