import CloudKit
import SwiftUI
import UIKit

/// Apple's own sharing sheet for the group hub, wrapped for SwiftUI. The owner picks people (Messages, Mail, or an email
/// or phone); iOS looks them up in iCloud and adds them as private, read-only participants.
/// Apple's sample wraps UICloudSharingController the same way: https://github.com/apple/sample-cloudkit-sharing
/// Docs: https://developer.apple.com/documentation/uikit/uicloudsharingcontroller
/// UNVERIFIED(U34): that `availablePermissions` [.allowPrivate, .allowReadOnly] hides the "anyone with the link" choice.
struct CloudSharingSheet: UIViewControllerRepresentable {
    let share: CKShare
    let container: CKContainer
    let title: String
    var onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(title: title, onDone: onDone) }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        share.publicPermission = .none
        let controller = UICloudSharingController(share: share, container: container)
        controller.availablePermissions = [.allowPrivate, .allowReadOnly]
        controller.delegate = context.coordinator
        controller.modalPresentationStyle = .formSheet
        return controller
    }

    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {}

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let title: String
        let onDone: () -> Void
        init(title: String, onDone: @escaping () -> Void) { self.title = title; self.onDone = onDone }

        func itemTitle(for csc: UICloudSharingController) -> String? { title }
        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) { onDone() }
        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) { onDone() }
        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) { onDone() }
    }
}

/// What the sheet needs, fetched when the owner taps "Invite people".
struct SharingContext: Identifiable {
    let id = UUID()
    let share: CKShare
    let container: CKContainer
    let title: String
}

extension AppModel {
    /// The hub's share for Apple's sharing sheet. Nil without real iCloud (tests, previews, `-noCloud`).
    @MainActor
    func sharingContext(group id: UUID) async -> SharingContext? {
        guard let g = group(id), g.remote?.role == .owner, let hub = g.remote?.hubZone,
              let ck = backend as? CloudKitBackend else { return nil }
        do {
            let (share, container) = try await ck.sharingContext(for: hub)
            return SharingContext(share: share, container: container, title: g.name)
        } catch {
            sharingError = Self.message(for: error)
            return nil
        }
    }
}
