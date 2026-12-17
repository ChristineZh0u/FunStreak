import SwiftUI

/// What a pushed page shows when its habit or group is gone (deleted, left, or not saved yet): a plain line and a way
/// back, never a blank page.
struct NotAvailableView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ContentUnavailableView {
            Label(tr("This is not available any more"), systemImage: "questionmark.circle")
        } actions: {
            Button(tr("Go back")) { dismiss() }.buttonStyle(.borderedProminent).tint(Color("WarmGreenText"))
                .accessibilityIdentifier("not-available-back")
        }
        .accessibilityIdentifier("not-available")
    }
}
