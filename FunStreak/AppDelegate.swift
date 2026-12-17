import CloudKit
import SwiftUI
import UIKit
import UserNotifications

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

/// Calls a push's completion handler exactly once, from whoever finishes first (the sync, or the timeout).
final class OnceCompletion {
    private var handler: ((UIBackgroundFetchResult) -> Void)?
    private let lock = NSLock()
    init(_ handler: @escaping (UIBackgroundFetchResult) -> Void) { self.handler = handler }
    func finish(_ result: UIBackgroundFetchResult) {
        lock.lock(); let h = handler; handler = nil; lock.unlock()
        h?(result)
    }
}

/// A tapped visible push (join request or answer), kept until the app can open the group (a cold-launch tap arrives before the UI exists).
/// Same idea as `ShareLinkInbox`.
final class NotifyRouter {
    static let shared = NotifyRouter()
    /// The CloudKit subscription ID of the tapped push.
    var tappedSubscriptionID: String?
    /// The post of a tapped likes-and-comments notification.
    var tappedPost: PendingPost?
    /// The local "Someone wants to join" note (it names no group).
    var tappedJoinNote = false
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Set at launch, or a tap that launches the app is lost (docs/NOTIFY_JOIN_PLAN.md 9).
        UNUserNotificationCenter.current().delegate = self
        #if DEBUG
        // UI tests: act as if the "Someone wants to join" note was tapped to open the app.
        if ProcessInfo.processInfo.arguments.contains("-simulateJoinTap") { NotifyRouter.shared.tappedJoinNote = true }
        #endif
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
        let sid = note?.subscriptionID ?? ""
        guard sid.hasPrefix("ss-") || PushAlert.idPrefixes.contains(where: { sid.hasPrefix($0) }) else { completionHandler(.noData); return }
        // The handler runs as soon as the sync is done (the app reports back), at the latest after 25 s: no fixed 20 s wait on
        // every push, which used up the background budget (review 1.10).
        let once = OnceCompletion(completionHandler)
        NotificationCenter.default.post(name: .publicStreakPush, object: once, userInfo: ["sid": sid])
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { once.finish(.newData) }
    }
}

extension AppDelegate {
    /// The app is open: still show the banner and play the sound (the system hides them by default).
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The Screen Time extension's fire notes ("almost out of time", "your fire went out", the morning result): when the app
        // is open it shows the same thing itself (the dying fire, the card line), so no banner on top.
        if notification.request.identifier.hasPrefix("fire-") { completionHandler([]); return }
        completionHandler([.banner, .sound])
    }

    /// A tap on a join push: remember which subscription it came from; the app opens that group.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let s = info["activityStreak"] as? String, let id = UUID(uuidString: s), let item = info["activityItem"] as? String {
            NotifyRouter.shared.tappedPost = PendingPost(streak: id, item: item)
            NotificationCenter.default.post(name: .notifyTapped, object: nil)
        } else if response.notification.request.identifier == AppModel.joinRequestNoteID {
            NotifyRouter.shared.tappedJoinNote = true
            NotificationCenter.default.post(name: .notifyTapped, object: nil)
        } else if let sid = CKNotification(fromRemoteNotificationDictionary: info)?.subscriptionID {
            NotifyRouter.shared.tappedSubscriptionID = sid
            NotificationCenter.default.post(name: .notifyTapped, object: nil)
        }
        completionHandler()
    }
}

extension Notification.Name {
    static let publicStreakPush = Notification.Name("fs.publicStreakPush")
    static let notifyTapped = Notification.Name("fs.notifyTapped")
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
