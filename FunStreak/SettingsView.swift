import SwiftUI

struct SettingsView: View {
    @AppStorage(L10n.storageKey) private var languageRaw = AppLanguage.system.rawValue

    var body: some View {
        NavigationStack {
            Form {
                Picker(tr("Language"), selection: $languageRaw) {
                    ForEach(AppLanguage.allCases) { Text(verbatim: $0.nativeName).tag($0.rawValue) }
                }
                .pickerStyle(.inline)
                #if DEBUG || M0_SPIKE
                Section {
                    NavigationLink { CloudKitSpikeView() } label: { Text(verbatim: "CloudKit spike (M0)") }
                } header: { Text(verbatim: "Developer") }
                #endif
            }
            .navigationTitle(tr("Settings"))
        }
    }
}
