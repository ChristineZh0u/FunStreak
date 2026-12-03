import CloudKit
import SwiftUI
import UIKit

/// Apple's own sharing sheet for the hub. The owner picks people (Messages, Mail, or an email or phone); iOS looks them
/// up in iCloud and adds them as private, read-only participants.
/// It is presented with UIKit from the top-most screen, not inside a SwiftUI `.sheet`: a UICloudSharingController
/// wrapped in a sheet can show blank or close at once, and fails when another sheet is already up.
/// Apple's sample presents it the same way: https://github.com/apple/sample-cloudkit-sharing
/// Docs: https://developer.apple.com/documentation/uikit/uicloudsharingcontroller
/// UNVERIFIED(U34): that `availablePermissions` [.allowPrivate, .allowReadOnly] hides the "anyone with the link" choice.
enum CloudSharingPresenter {
    /// Kept alive while the sheet is up (the controller holds its delegate weakly).
    @MainActor private static var current: Coordinator?

    /// Shows the sheet. False when there is no screen to show it on. `onDone` gets the error if the share failed.
    @MainActor @discardableResult
    static func present(_ ctx: SharingContext, onDone: @escaping (Error?) -> Void) -> Bool {
        guard let top = topViewController() else { return false }
        ctx.share.publicPermission = .none
        let controller = UICloudSharingController(share: ctx.share, container: ctx.container)
        controller.availablePermissions = [.allowPrivate, .allowReadOnly]
        let coordinator = Coordinator(title: ctx.title) { error in
            current = nil
            onDone(error)
        }
        current = coordinator
        controller.delegate = coordinator
        controller.modalPresentationStyle = .formSheet
        controller.popoverPresentationController?.sourceView = top.view
        top.present(controller, animated: true)
        return true
    }

    @MainActor private static func topViewController() -> UIViewController? {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let title: String
        let onDone: (Error?) -> Void
        init(title: String, onDone: @escaping (Error?) -> Void) { self.title = title; self.onDone = onDone }

        func itemTitle(for csc: UICloudSharingController) -> String? { title }
        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) { onDone(error) }
        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) { onDone(nil) }
        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) { onDone(nil) }
    }
}

/// What the sheet needs, fetched when the owner taps "Invite people".
struct SharingContext: Identifiable {
    let id = UUID()
    let share: CKShare
    let container: CKContainer
    let title: String
}
