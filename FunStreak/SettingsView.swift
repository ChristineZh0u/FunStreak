import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(L10n.storageKey) private var languageRaw = AppLanguage.system.rawValue
    @AppStorage("displayName") private var displayName = ""
    @State private var confirmDeleteAll = false

    var body: some View {
        NavigationStack {
            Form {
                Picker(tr("Language"), selection: $languageRaw) {
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.nativeName).foregroundStyle(Theme.text).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .campfireRow()

                if model.cloudEnabled {
                    Section {
                        TextField(model.displayName, text: $displayName).foregroundStyle(Theme.text)
                    } header: {
                        Text(tr("Your name in groups")).foregroundStyle(Theme.textSecondary)
                    } footer: {
                        Text(tr("Shown to the people in your groups.")).foregroundStyle(Theme.textSecondary)
                    }
                    .campfireRow()
                    Section {
                        Button(SharingTexts.deleteAllTitle, role: .destructive) { confirmDeleteAll = true }
                            .disabled(model.sharingBusy)
                    } header: {
                        Text(tr("Shared groups")).foregroundStyle(Theme.textSecondary)
                    }
                    .campfireRow()
                }

                // Developer only: never in a TestFlight or App Store (Release) build.
                #if DEBUG
                Section {
                    NavigationLink { CloudKitSpikeView() } label: { Text(verbatim: "CloudKit spike (M0)").foregroundStyle(Theme.text) }
                } header: { Text(verbatim: "Developer").foregroundStyle(Theme.textSecondary) }
                .campfireRow()
                #endif
            }
            .campfireScreen()
            .navigationTitle(tr("Settings"))
            .confirmationDialog(SharingTexts.deleteAllTitle, isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button(SharingTexts.deleteAllTitle, role: .destructive) { Task { await model.deleteAllSharedData() } }
            } message: { Text(SharingTexts.deleteAllMessage) }
        }
    }
}
