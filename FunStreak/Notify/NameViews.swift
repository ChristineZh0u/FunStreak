import SwiftUI

/// The name field (docs/NOTIFY_JOIN_PLAN.md 4): 1 to 30 characters, never "Me". Other people see it.
struct NameField: View {
    @Binding var name: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(tr("What should your friends call you?")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
            TextField(tr("Your name"), text: $name)
                .textInputAutocapitalization(.words)
                .foregroundStyle(Theme.text)
                .onChange(of: name) { _, new in if new.count > NameRule.maxLength { name = String(new.prefix(NameRule.maxLength)) } }
                .accessibilityIdentifier("name-field")
            Text(tr("The people in your shared streaks see this name.")).font(.footnote).foregroundStyle(Theme.textSecondary)
            AvatarRow()                                   // the first name step also offers the picture (a default is already set)
        }
    }
}

/// Asked before the first invite (the person cannot create a shared streak without a name).
struct NameSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let onDone: () -> Void
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section { NameField(name: $name) }.campfireRow()
                Section {
                    Button(tr("Continue")) {
                        if model.setDisplayName(name) { dismiss(); onDone() }
                    }
                    .buttonStyle(.campfirePrimary)
                    .disabled(NameRule.check(name) == nil)
                    .accessibilityIdentifier("name-continue")
                }
                .listRowBackground(Color.clear)
            }
            .campfireScreen()
            .navigationTitle(tr("Your name"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
