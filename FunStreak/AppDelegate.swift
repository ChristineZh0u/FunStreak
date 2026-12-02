import CloudKit
import SwiftUI
import UIKit

/// A tapped share link delivered by iOS. The app then asks to join the group (UNVERIFIED(U13): needs a TestFlight build to try).
final class ShareLinkInbox: ObservableObject {
    static let shared = ShareLinkInbox()
    @Published var url: URL?
}

final class ShareSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// iOS calls this when someone taps an iCloud share link while the app is installed.
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        if let url = cloudKitShareMetadata.share.url { DispatchQueue.main.async { ShareLinkInbox.shared.url = url } }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // CKSyncEngine hears about other people's changes through silent pushes (UNVERIFIED(U6): M0 steps 9 and 10).
        application.registerForRemoteNotifications()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = ShareSceneDelegate.self
        return configuration
    }

    #if DEBUG || M0_SPIKE
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        SpikeLog.shared.add(.info, "push", "registered for remote notifications")
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        SpikeLog.shared.add(.fail, "push", "registration failed: \(error.localizedDescription)")
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        let note = CKNotification(fromRemoteNotificationDictionary: userInfo)
        SpikeLog.shared.add(.pass, "10b push received", "type \(note?.notificationType.rawValue ?? -1), subscription \(note?.subscriptionID ?? "nil")")
        completionHandler(.newData)
    }
    #endif
}

enum AppBackend {
    /// The real iCloud backend, unless this is a unit test run or a UI test that passes `-noCloud`.
    static func make() -> SharingBackend? {
        let env = ProcessInfo.processInfo
        if env.environment["XCTestConfigurationFilePath"] != nil || env.arguments.contains("-noCloud") { return nil }
        return CloudKitBackend()
    }
}
