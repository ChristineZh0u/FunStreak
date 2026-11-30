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
            }
            .navigationTitle(tr("Settings"))
        }
    }
}
