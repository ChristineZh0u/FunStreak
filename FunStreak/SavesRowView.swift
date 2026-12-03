import SwiftUI

/// The streak-save pool shown under the hero: three ice-flame slots, filled or empty, and a count. Tapping opens a
/// short explainer. One pool per user, shared across all habits, capped at 3.
struct SavesRowView: View {
    let available: Int
    let cap: Int
    @State private var explaining = false

    var body: some View {
        Button { explaining = true } label: {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(0..<cap, id: \.self) { i in
                        FlameImage(state: .ice, size: 22).opacity(i < available ? 1 : 0.25)
                    }
                }
                Text(tr("\(available) streak saves")).font(.subheadline).foregroundStyle(Theme.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tr("\(available) streak saves, of \(cap)")))
        .accessibilityHint(Text(tr("Learn how streak saves work")))
        .sheet(isPresented: $explaining) { SavesExplainerSheet(available: available, cap: cap) }
    }
}

/// A short explainer: what a save does, how to earn one, how to use it, and the cap.
struct SavesExplainerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let available: Int
    let cap: Int

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        FlameImage(state: .ice, size: 44)
                        VStack(alignment: .leading) {
                            Text(tr("Streak saves")).font(.headline)
                            Text(tr("\(available) of \(cap) ready")).font(.subheadline).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                .campfireRow()
                Section {
                    Label(tr("A save keeps a streak alive when you miss a day."), systemImage: "snowflake")
                    Label(tr("Earn one for every 7 in a row, up to 3."), systemImage: "gift")
                    Label(tr("Use it from the reminder when you miss a day."), systemImage: "hand.tap")
                    Label(tr("A saved day keeps your streak but doesn’t add to it."), systemImage: "equal.circle")
                }
                .campfireRow()
            }
            .campfireScreen()
            .navigationTitle(tr("Streak saves"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("OK")) { dismiss() } } }
        }
    }
}
