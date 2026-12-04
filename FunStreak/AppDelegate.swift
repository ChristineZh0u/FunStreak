import CloudKit
import SwiftUI
import UIKit

/// A tapped invitation delivered by iOS (after its own "Join?" prompt). The app accepts it (UNVERIFIED(U13), U26 for a cold launch).
final class ShareLinkInbox: ObservableObject {
    static let shared = ShareLinkInbox()
    @Published var url: URL?
}

final class ShareSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// Tapped while the app is already running.
    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        deliver(cloudKitShareMetadata)
    }

    /// Tapped while the app was NOT running: iOS passes the metadata here, and does not call the method above
    /// (review point 26, UNVERIFIED(U26)).
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let metadata = connectionOptions.cloudKitShareMetadata { deliver(metadata) }
        // A tapped funstreak://join link that launched the app (Plan B, D2).
        if let url = connectionOptions.urlContexts.first?.url { DispatchQueue.main.async { ShareLinkInbox.shared.url = url } }
    }

    /// A tapped funstreak://join link while the app runs.
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first?.url { DispatchQueue.main.async { ShareLinkInbox.shared.url = url } }
    }

    private func deliver(_ metadata: CKShare.Metadata) {
        if let url = metadata.share.url { DispatchQueue.main.async { ShareLinkInbox.shared.url = url } }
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

    #if DEBUG
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        SpikeLog.shared.add(.info, "push", "registered for remote notifications")
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        SpikeLog.shared.add(.fail, "push", "registration failed: \(error.localizedDescription)")
    }
    #endif

    /// A silent push. Shared streaks subscribe to their public-database tags (`ss-<tag>`): sync now instead of waiting
    /// for the next open. Private-database pushes are handled by CKSyncEngine itself.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        let note = CKNotification(fromRemoteNotificationDictionary: userInfo)
        #if DEBUG
        SpikeLog.shared.add(.pass, "10b push received", "type \(note?.notificationType.rawValue ?? -1), subscription \(note?.subscriptionID ?? "nil")")
        #endif
        guard note?.subscriptionID?.hasPrefix("ss-") == true else { completionHandler(.noData); return }
        NotificationCenter.default.post(name: .publicStreakPush, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { completionHandler(.newData) }   // time for the sync to run
    }
}

extension Notification.Name {
    static let publicStreakPush = Notification.Name("fs.publicStreakPush")
}

enum AppBackend {
    /// The real iCloud backend, unless this is a unit test run or a UI test that passes `-noCloud`.
    static func make() -> SharingBackend? {
        let env = ProcessInfo.processInfo
        if env.environment["XCTestConfigurationFilePath"] != nil || env.arguments.contains("-noCloud") { return nil }
        return CloudKitBackend()
    }

    /// Plan B: the public database, with the same rule as `make()`.
    static func makePublic() -> PublicStore? {
        let env = ProcessInfo.processInfo
        if env.environment["XCTestConfigurationFilePath"] != nil || env.arguments.contains("-noCloud") { return nil }
        return CloudKitPublicStore()
    }
}
