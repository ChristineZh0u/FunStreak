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
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.nativeName).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                .campfireRow()

                if model.cloudEnabled {
                    Section {
                        TextField(model.displayName, text: $displayName)
                    } header: {
                        Text(tr("Your name in groups"))
                    } footer: {
                        Text(tr("Shown to the people in your groups."))
                    }
                    .campfireRow()
                    Section {
                        Button(SharingTexts.deleteAllTitle, role: .destructive) { confirmDeleteAll = true }
                            .disabled(model.sharingBusy)
                    } header: {
                        Text(tr("Shared groups"))
                    }
                    .campfireRow()
                }

                #if DEBUG || M0_SPIKE
                Section {
                    NavigationLink { CloudKitSpikeView() } label: { Text(verbatim: "CloudKit spike (M0)") }
                } header: { Text(verbatim: "Developer") }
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
